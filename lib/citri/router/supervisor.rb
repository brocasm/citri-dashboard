# frozen_string_literal: true

require 'json'
require 'socket'
require_relative 'catalog'
require_relative 'ports'
require_relative '../dashboard/rack_support'

module Citri
  module Router
    # Engine child supervisor (Phase 5, P5-D13): spawn, readiness, kill, restart
    # policy, and the single engine table the router reads. Everything that
    # touches the OS (spawn/kill/reap/log/port/sleep/clock) is injected so the
    # state machine is testable with no real child. The supervisor is the sole
    # Process.wait2 caller: a reaper thread waits each child (P5-D13).
    class Supervisor
      include Citri::Dashboard::RackSupport::HostGuard

      # Restart policy (P5-D13): max 3 attempts, backoff 2 s / 5 s / 10 s.
      MAX_ATTEMPTS = 3
      BACKOFF = [2, 5, 10].freeze
      LOG_TAIL_BYTES = 2048
      FORBIDDEN_RESTART_RE = /model not found|draft not found/i
      # A dying engine can hold its GPU memory for tens of seconds past TERM
      # (WEBrick graceful shutdown unloading ~18 GB of weights). The next
      # engine's boot-time memory planner must not see that memory, so a
      # stop waits for the real exit and escalates to KILL after TERM_GRACE.
      TERM_GRACE = 15
      TERM_DEADLINE = 90

      attr_writer :prober, :sleep, :reserve, :spawn

      def initialize(catalog:, spawn:, kill:, reap:, log_io:, sleep:, clock:,
                     prober: nil, reserve: nil, watch: true)
        @catalog = catalog
        @spawn = spawn
        @kill = kill
        @reap = reap
        @log_io = log_io
        @sleep = sleep
        @clock = clock
        @prober = prober || lambda { |port|
          begin
            sock = Socket.tcp('127.0.0.1', port, connect_timeout: 0.5)
            sock.close
            true
          rescue StandardError
            false
          end
        }
        @reserve = reserve || -> { Ports.reserve }
        @watch = watch
        @engines = {}
        @mutex = Mutex.new
        @reaper_threads = {}
        @shutdown_done = false
      end

      # Start `backend` (blocking readiness). Returns {ok:, code:, ...}.
      # Concurrent start while the engine is `starting` returns `busy`.
      def start(backend, deadline: 600)
        entry = @catalog[backend]
        return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry

        @mutex.synchronize do
          current = @engines[backend]
          if current && %w[starting ready restarting].include?(current[:state])
            return { ok: false, code: 'busy', error: 'engine busy' }
          end

          # HF15: requests counts requests routed to this backend; started_at
          # is stamped when the engine becomes ready (uptime anchor).
          @engines[backend] = { ru: entry[:ru], models: entry[:models], pid: nil, port: nil,
                                state: 'starting', attempts: 0, log: +'',
                                requests: 0, started_at: nil }
        end

        spawn_with_retry(backend, deadline)
      end

      # Stop the engine: TERM to the child pid, then `stopped`.
      def stop(backend)
        entry = @engines[backend]
        return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry
        return { ok: true, code: nil } if entry[:state] == 'stopped'

        terminate(backend)
        @mutex.synchronize { entry[:state] = 'stopped' }
        { ok: true, code: nil }
      end

      # Stop every engine that is running, then start `backend`.
      def switch(backend)
        running = @engines.select { |_name, entry| %w[starting ready restarting].include?(entry[:state]) }
        running.each_key do |name|
          next if name == backend

          stop(name)
        end
        start(backend)
      end

      # Manual restart: refuses past MAX_ATTEMPTS and on abort-class log tails.
      def restart(backend, deadline: 600)
        entry = @engines[backend]
        return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry

        if entry[:attempts] >= MAX_ATTEMPTS
          return { ok: false, code: 'restart_limit', error: "restart attempts capped at #{MAX_ATTEMPTS}" }
        end
        tail = log_tail(backend)
        if tail.match?(FORBIDDEN_RESTART_RE)
          return { ok: false, code: 'restart_refused', error: 'abort-class exit: not restarted' }
        end

        terminate(backend)
        @mutex.synchronize do
          entry[:state] = 'restarting'
          entry[:attempts] += 1
          backoff = BACKOFF[entry[:attempts] - 1] || BACKOFF.last
          @sleep.call(backoff)
        end
        spawn_with_retry(backend, deadline)
      end

      # Snapshot for one backend (copy: mutating it never corrupts the table).
      def status(backend)
        entry = @engines[backend]
        return nil unless entry

        @mutex.synchronize { entry.dup }
      end

      # Full table copy: {backend => entry-dup}.
      def statuses
        @mutex.synchronize { @engines.transform_values(&:dup) }
      end

      # HF15: count one completion request routed to `backend` (router calls
      # this at forward time — honest "requests routed to this backend").
      # Never raises on an unknown backend: the counter is best-effort.
      def count_request(backend)
        @mutex.synchronize do
          entry = @engines[backend]
          entry[:requests] = (entry[:requests] || 0) + 1 if entry
        end
      end

      # Backend currently mounted (ready), for /v1/* fallback routing.
      def mounted
        @engines.find { |_name, entry| entry[:state] == 'ready' }
      end

      # Autostart (W3-T3): start each listed backend in order after the HTTP
      # listener is up. Unknown names warn and are skipped; a failed start
      # warns too — never a boot failure. Sequential by design: order is kept.
      # `names` is a list of backend names; `logger` must answer `warn`.
      def autoup!(names, logger: Kernel)
        names.each do |name|
          unless @catalog[name]
            logger.warn("citri-server: autoup: unknown backend #{name.inspect} - skipped")
            next
          end

          result = start(name)
          next if result[:ok]

          logger.warn("citri-server: autoup: #{name} failed (#{result[:code]}): #{result[:error]}")
        end
      end

      # TERM every live child, then wait. Idempotent, safe from at_exit.
      def shutdown!
        return if @shutdown_done

        @shutdown_done = true
        pids = @engines.values.filter_map { |entry| entry[:pid] if entry[:pid] }
        pids.each do |pid|
          begin
            @kill.call(pid, 'TERM')
          rescue StandardError
            nil
          end
        end
        @reaper_threads.each_value do |thread|
          thread&.join(2)
        rescue StandardError
          nil
        end
      end

      private

      # Reserve a port (3 attempts, P5-D4), spawn the child, then wait for
      # readiness. On EADDRINUSE-class death: retry with a fresh port; after
      # MAX_ATTEMPTS reserve failures: `port_exhausted`.
      def spawn_with_retry(backend, deadline)
        entry = @engines[backend]
        attempts = 0
        begin
          attempts += 1
          port = @reserve.call
          pid = spawn_child(backend, port)
          @mutex.synchronize do
            entry[:pid] = pid
            entry[:port] = port
          end
          start_reaper(backend, pid) if @watch

          result = wait_ready(backend, port, deadline)
          result[:port] = port
          if result[:ok]
            @mutex.synchronize do
              entry[:state] = 'ready'
              entry[:code] = nil
              entry[:started_at] = @clock.call # HF15: uptime anchor
            end
            return result
          end

          # Not ready: the child is dead (engine_exited) or alive (timeout).
          pid = entry[:pid]
          terminate(backend)
          @mutex.synchronize do
            entry[:state] = 'failed'
            entry[:code] = result[:code]
            entry[:log_tail] = result[:log_tail] if result[:log_tail]
            entry[:pid] = nil
          end
          result[:pid] = pid
          result[:log_tail] ||= log_tail(backend)
          return result
        rescue Errno::EADDRINUSE
          kill_spawned(backend)
          if attempts >= MAX_ATTEMPTS
            @mutex.synchronize do
              entry[:state] = 'failed'
              entry[:code] = 'port_exhausted'
              entry[:pid] = nil
            end
            return { ok: false, code: 'port_exhausted', error: 'port reservation exhausted' }
          end

          retry
        rescue StandardError => e
          @mutex.synchronize do
            entry[:state] = 'failed'
            entry[:code] = 'spawn_failed'
            entry[:pid] = nil
          end
          return { ok: false, code: 'spawn_failed', error: e.message }
        end
      end

      def spawn_child(backend, port)
        argv = engine_argv(backend, port)
        io = @log_io.call(backend)
        @spawn.call(argv, io)
      end

      # P5-D5: fixed argv, rackup -s webrick, 127.0.0.1, reserved port.
      def engine_argv(backend, port)
        entry = @catalog[backend]
        ['rackup', '-s', 'webrick', '-o', '127.0.0.1', '-p', port.to_s, entry[:ru].to_s]
      end

      # Readiness loop: the child dying wins over the port; else TCP connect
      # every POLL_SECONDS up to `deadline` (default 600 s, P5-D13). The clock
      # is sampled once per poll (injected, deterministic).
      POLL_SECONDS = 0.5

      def wait_ready(backend, port, deadline)
        started = @clock.call
        loop do
          return { ok: false, code: 'engine_exited', log_tail: log_tail(backend) } if child_dead?(backend)
          return { ok: true, code: nil } if @prober.call(port)
          return { ok: false, code: 'timeout', error: "readiness timed out after #{deadline} s" } if @clock.call - started >= deadline

          @sleep.call(POLL_SECONDS)
        end
      end

      def child_dead?(backend)
        entry = @engines[backend]
        return false unless entry[:pid]

        @reap.call(entry[:pid]) == true
      end

      # The sole wait2 caller (P5-D13): one thread per child. On death it marks
      # the engine `failed` with `engine_exited` and applies the restart policy.
      def start_reaper(backend, pid)
        @reaper_threads[backend] = Thread.new do
          begin
            @reap.call(pid) # blocks until the child is reaped
            @mutex.synchronize do
              entry = @engines[backend]
              next unless entry && entry[:pid] == pid
              next unless %w[starting ready restarting].include?(entry[:state])

              entry[:state] = 'failed'
              entry[:code] = 'engine_exited'
              entry[:log_tail] = log_tail(backend)
            end
            maybe_restart(backend)
          rescue StandardError
            nil
          end
        end
      end

      # Automatic restart (D-3): capped at MAX_ATTEMPTS, never for abort-class
      # log tails (P5-D13).
      def maybe_restart(backend)
        entry = @engines[backend]
        return unless entry
        return if entry[:attempts] >= MAX_ATTEMPTS
        return if log_tail(backend).match?(FORBIDDEN_RESTART_RE)

        @mutex.synchronize do
          entry[:attempts] += 1
          backoff = BACKOFF[entry[:attempts] - 1] || BACKOFF.last
        end
        @sleep.call(backoff)
        entry = @engines[backend]
        return unless entry && entry[:state] == 'failed'

        @mutex.synchronize { entry[:state] = 'starting' }
        spawn_with_retry(backend, 600)
      end

      def reap_thread(backend)
        @reaper_threads[backend]
      end

      def kill_child(backend)
        entry = @engines[backend]
        pid = entry && entry[:pid]
        return unless pid

        begin
          @kill.call(pid, 'TERM')
        rescue StandardError
          nil
        end
      end

      # TERM the child, wait for the real exit, escalate to KILL after
      # TERM_GRACE, give up (state still advances) at TERM_DEADLINE. VRAM is
      # released at child death; `switch`/`restart` must not spawn the next
      # engine before that (muse 0.3.2 aborts boot when free VRAM is short).
      def terminate(backend)
        entry = @engines[backend]
        pid = entry && entry[:pid]
        return unless pid

        kill_child(backend)
        started = @clock.call
        killed = false
        until child_dead?(backend)
          elapsed = @clock.call - started
          break if elapsed >= TERM_DEADLINE

          if !killed && elapsed >= TERM_GRACE
            begin
              @kill.call(pid, 'KILL')
            rescue StandardError
              nil
            end
            killed = true
          end
          @sleep.call(POLL_SECONDS)
        end
        reap_thread(backend)&.join(2)
      end

      # Kill a child spawned during a failed reserve attempt (best-effort).
      def kill_spawned(backend)
        entry = @engines[backend]
        pid = entry && entry[:pid]
        return unless pid

        begin
          @kill.call(pid, 'TERM')
        rescue StandardError
          nil
        end
        @mutex.synchronize do
          entry[:pid] = nil if entry && entry[:pid] == pid
        end
      end

      # Last LOG_TAIL_BYTES of the backend log, for engine_exited reports.
      # The log io may be append-only (StringIO): seek back to the tail first.
      def log_tail(backend)
        io = @log_io.call(backend)
        return '' unless io.respond_to?(:read)

        begin
          size = io.size if io.respond_to?(:size)
          io.seek([size - LOG_TAIL_BYTES, 0].max) if size
          io.read.to_s
        rescue StandardError
          ''
        end
      end
    end
  end
end
