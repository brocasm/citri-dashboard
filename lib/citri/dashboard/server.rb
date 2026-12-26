# frozen_string_literal: true

require 'socket'
require 'io/wait'
require 'open3'
require 'json'
require 'securerandom'
require 'etc'
require 'time'
require 'tmpdir'
require 'fileutils'
require 'openssl'
require 'tempfile'
require 'rbconfig'
require_relative 'updater'
require 'citri/router'
require 'rackup'
require 'rackup/handler/webrick'

module Citri
  module Dashboard
    # Control daemon (Phase 2, Wave 3; Phase 5 unified): newline-delimited
    # JSON over a 0600 unix socket, JSONL audit log. The runner is injectable
    # (SupervisorRunner in production, fakes in tests): engine control goes
    # straight to the router supervisor — no privileged helpers anywhere (P5).
    module Server
      BACKENDS = { 'qwen4' => 'citri-qwen4.service', 'muse' => 'citri-muse.service' }.freeze
      ACTIONS = %w[status start stop restart switch update].freeze
      MUTATING = %w[start stop restart switch update].freeze
      CONFIRM_REQUIRED = %w[stop restart switch update].freeze
      MAX_LINE = 4096
      # P5 hotfix 8: the wall-clock budgets must cover a full engine boot
      # (40-60 s observed in prod). One constant so the daemon ActionGuard
      # and the Bridge read deadline never disagree.
      ACTION_TIMEOUT = 300
      # Manual update budget (info-update-release): must outlive the worst
      # case of the whole gem list — each engine gem compiles llama.cpp from
      # source (Updater::INSTALL_TIMEOUT_S per gem, 4 gems + fetch slack).
      # UPDATE_TIMEOUT < 4 * INSTALL_TIMEOUT_S killed the worker mid-build
      # (the 2026-12-26 update_failed); the HTTP bridge must wait longer
      # than this, so its deadline is derived from this constant.
      UPDATE_TIMEOUT = 3860
      # Supervisor codes are part of the daemon vocabulary (W3-T2): the
      # SupervisorRunner adapter carries them through on failed actions.
      CODES = %w[invalid_request invalid_action invalid_backend bad_token busy timeout
                 spawn_failed stop_failed start_failed update_failed unknown_error
                 engine_exited model_not_loaded port_exhausted restart_limit restart_refused].freeze
      AUDIT_KEYS = %w[ts action backend unit result code exit_status duration_ms error token_ok].freeze

      class Error < StandardError
        attr_reader :exit_status

        def initialize(message, exit_status: nil)
          super(message)
          @exit_status = exit_status
        end
      end

      class Daemon
        def initialize(socket_path:, token_path:, audit_path:, runner: nil,
                     logger: $stderr, guard: ACTION_TIMEOUT, updater: nil, on_restart: nil)
          @socket_path = socket_path
          @token_path = token_path
          @audit_path = audit_path
          @runner = runner
          @logger = logger
          @guard = guard
          @updater = updater
          @on_restart = on_restart
          @restart_pending = false
          @restart_mutex = Mutex.new
          @mutex = Mutex.new
          @audit_mutex = Mutex.new
          @audit_recent = []
          @server = nil
          @running = false
        end

        def run
          validate_token_file!
          @server = Socket.unix_server_socket(@socket_path)
          File.chmod(0o600, @socket_path)
          @running = true
          install_signal_traps
          accept_loop
        ensure
          cleanup
        end

        # Test/dev helper: serve connections until stopped.
        def serve_thread
          @server = Socket.unix_server_socket(@socket_path)
          File.chmod(0o600, @socket_path)
          @running = true
          Thread.new { accept_loop }
        end

        # Accept loop: service each connection in a thread so a slow action
        # does not block new connections. Stops quietly when the server closes.
        def accept_loop
          loop do
            begin
              readable, _w, _e = IO.select([@server], nil, nil, 0.5)
            rescue IOError, Errno::EBADF
              break
            end
            next unless readable

            conn, _addr = @server.accept_nonblock(exception: false)
            next if conn.nil? || conn == :wait_readable

            Thread.new { handle_connection(conn) }
          end
        end

        def stop
          @running = false
          @server&.close
          cleanup_socket
        end

        # --- connection handling ---

        def handle_connection(conn)
          # Bounded request read: wait up to 2 s for a full line, reject longer.
          deadline = monotonic_ms + 2000
          line = +''
          while line.bytesize <= MAX_LINE + 1
            break unless conn.wait_readable([0, (deadline - monotonic_ms) / 1000.0].max)
            chunk = conn.readpartial(MAX_LINE + 1)
            break if chunk.nil?
            line << chunk
            break if line.end_with?("\n")
          end
          return unless line.end_with?("\n")

          reply = handle_request(line)
          conn.write("#{JSON.generate(reply)}\n")
          maybe_restart
        rescue StandardError => e
          warn("control connection error: #{e.class}: #{e.message}")
          conn.write(%({"ok":false,"code":"unknown_error"}\n))
        ensure
          conn.close rescue nil
        end

        # Public for tests: one request -> one response hash.
        def handle_request(line)
          req = parse_request(line)
          if req.nil?
            # Unparsable/oversized: no fields to trust; token_ok stays false.
            audit({}, 'invalid_request', token_ok: false)
            return error_reply(nil, 'invalid_request')
          end

          action = req['action']
          unless action.is_a?(String) && ACTIONS.include?(action)
            audit(req, 'invalid_action', token_ok: token_valid_for_request(req))
            return error_reply(req, 'invalid_action')
          end

          token_ok = token_valid_for_request(req)
          unless token_ok
            audit(req, 'bad_token', token_ok: false)
            return error_reply(req, 'bad_token')
          end

          backend = req['backend']
          # `update` needs no backend (the server owns the gem list); any
          # backend field on it is ignored. Other non-status actions require
          # an allowlisted backend.
          if action != 'status' && action != 'update' && !(backend.is_a?(String) && BACKENDS.key?(backend))
            audit(req, 'invalid_backend', token_ok: true)
            return error_reply(req, 'invalid_backend')
          end

          return status_reply(req, token_ok: true) if action == 'status'

          unless MUTATING.include?(action)
            audit(req, 'invalid_action', token_ok: true)
            return error_reply(req, 'invalid_action')
          end

          if CONFIRM_REQUIRED.include?(action) && req['confirm'] != true
            audit(req, 'invalid_request', token_ok: true)
            return error_reply(req, 'invalid_request')
          end

          unless @mutex.try_lock
            audit(req, 'busy', token_ok: true)
            return error_reply(req, 'busy')
          end
          begin
            action == 'update' ? run_update(req) : run_mutating_action(req, action, backend)
          ensure
            @mutex.unlock
          end
        end

        private

        def parse_request(line)
          stripped = line.to_s.chomp
          return nil if stripped.bytesize > MAX_LINE

          parsed = JSON.parse(stripped)
          return nil unless parsed.is_a?(Hash)

          parsed
        rescue JSON::ParserError
          nil
        end

        # Token is read per request (rotation-friendly); constant-time compare.
        def token_valid_for_request(req)
          tok = req['token']
          return false unless tok.is_a?(String)

          file = read_token_file
          return false if file.nil?

          OpenSSL.fixed_length_secure_compare(tok, file)
        rescue OpenSSL::OpenSSLError, ArgumentError
          false
        end

        def read_token_file
          return nil unless File.file?(@token_path)

          File.read(@token_path).strip
        end

        def validate_token_file!
          unless File.file?(@token_path)
            raise Error, "token file missing: #{@token_path}"
          end

          mode = File.stat(@token_path).mode
          unless (mode & 0o077) == 0
            raise Error, "token file #{@token_path} must be owner-only (mode & 0o077 == 0)"
          end
        end

        def status_reply(req, token_ok:)
          backends = BACKENDS.map do |name, unit|
            state = runner_state(unit)
            { 'backend' => name, 'unit' => unit, 'state' => state, 'active' => state == 'active' }
          end
          {
            'ok' => true, 'action' => 'status', 'busy' => @mutex.locked?,
            'backends' => backends, 'recent' => recent_entries
          }
        end

        def runner_state(unit)
          @runner.is_active(unit)
        rescue StandardError
          'unknown'
        end

        def run_mutating_action(req, action, backend)
          unit = BACKENDS.fetch(backend)
          case action
          when 'start', 'restart' then start_or_restart(req, action, backend, unit)
          when 'stop' then simple_action(req, 'stop', backend, unit)
          when 'switch' then switch_action(req, backend, unit)
          end
        end

        # Manual update (info-update-release): the server-owned gem list runs
        # inside the busy lock under UPDATE_TIMEOUT. Success marks @restart_pending
        # (the reply is written first, then on_restart fires once); any failure
        # answers update_failed/timeout with a truncated error and no restart.
        # No token, URL or path in audit/reply; the installed list is never audited.
        def run_update(req)
          started = monotonic_ms
          result = begin
            ActionGuard.call(UPDATE_TIMEOUT, nil) { (@updater || Updater.new).update }
          rescue ActionGuard::TimedOut
            raise TimeoutError
          end
          duration = monotonic_ms - started
          if result.is_a?(Hash) && result[:ok]
            @restart_mutex.synchronize { @restart_pending = true }
            audit(req, 'ok', token_ok: true, duration_ms: duration)
            return { 'ok' => true, 'action' => 'update', 'restart' => true,
                     'installed' => Array(result[:installed]).map { |e| { 'gem' => e[:gem], 'version' => e[:version] } } }
          end

          failed = result.is_a?(Hash) ? result[:failed] : nil
          gem = failed.is_a?(Hash) ? failed[:gem] : nil
          code = failed.is_a?(Hash) ? failed[:code] : 'update_failed'
          error = "#{gem}: #{code}"
          audit(req, 'update_failed', token_ok: true, duration_ms: duration, error: trunc(error))
          error_reply(req, 'update_failed', error: "update failed: #{gem} (#{code})")
        rescue TimeoutError
          audit(req, 'timeout', token_ok: true, duration_ms: monotonic_ms - started)
          error_reply(req, 'timeout')
        rescue StandardError => e
          audit(req, 'update_failed', token_ok: true, error: trunc(e.message))
          error_reply(req, 'update_failed', error: e.message[0, 200])
        end

        # After a successful reply is on the wire, fire on_restart exactly once
        # (systemd Restart=always brings the process back with the new gems).
        # A failed reply write never reaches here: gems stay installed side by
        # side and the next start uses them.
        def maybe_restart
          fire = @restart_mutex.synchronize do
            return false unless @restart_pending

            @restart_pending = false
            true
          end
          return false unless fire
          return false unless @on_restart

          @on_restart.call
          true
        rescue StandardError => e
          warn("control restart failed: #{e.class}: #{e.message}")
          false
        end

        def start_or_restart(req, action, backend, unit)
          if runner_state(unit) == 'failed'
            begin
              @runner.reset_failed(unit)
            rescue StandardError
              # best-effort; the start attempt below reports the real failure
            end
          end
          simple_action(req, action, backend, unit)
        end

        def simple_action(req, action, backend, unit)
          started = monotonic_ms
          out, err, status = guarded_call(:apply, action, unit)
          exit_status = status.exitstatus || (status.success? ? 0 : 1)
          duration = monotonic_ms - started
          ok = status.success?
          # W3-T2: the runner may carry a supervisor code (engine_exited,
          # port_exhausted...) — prefer it over the generic "<action>_failed".
          code = ok ? nil : runner_code(out) || "#{action}_failed"
          audit(req, ok ? 'ok' : "#{action}_failed", token_ok: true,
                unit: unit, exit_status: exit_status, duration_ms: duration,
                error: trunc(err))
          { 'ok' => ok, 'action' => action, 'backend' => backend, 'unit' => unit,
            'exit_status' => exit_status, 'duration_ms' => duration,
            'code' => code, 'error' => ok ? nil : trunc(err) }
        rescue TimeoutError
          audit(req, 'timeout', token_ok: true, unit: unit, duration_ms: monotonic_ms - started)
          error_reply(req, 'timeout', unit: unit)
        rescue StandardError => e
          audit(req, 'spawn_failed', token_ok: true, unit: unit, error: trunc(e.message))
          error_reply(req, 'spawn_failed', unit: unit, error: e.message)
        end

        def switch_action(req, backend, unit)
          # Stop every other allowlisted unit that is active, in allowlist order.
          BACKENDS.each do |name, other|
            next if other == unit
            next unless runner_state(other) == 'active'

            started = monotonic_ms
            _out, err, status = guarded_call(:apply, 'stop', other)
            unless status.success?
              audit(req, 'stop_failed', token_ok: true, unit: other,
                    exit_status: status.exitstatus, duration_ms: monotonic_ms - started,
                    error: trunc(err))
              return error_reply(req, 'stop_failed', unit: other, error: trunc(err))
            end
          end

          # Target already active? ok:true without a start call.
          if runner_state(unit) == 'active'
            audit(req, 'ok', token_ok: true, unit: unit, exit_status: 0, duration_ms: 0)
            return { 'ok' => true, 'action' => 'switch', 'backend' => backend, 'unit' => unit,
                     'exit_status' => 0, 'duration_ms' => 0, 'code' => nil, 'error' => nil }
          end

          started = monotonic_ms
          _out, err, status = guarded_call(:apply, 'start', unit)
          ok = status.success?
          code = ok ? nil : runner_code(_out) || 'start_failed'
          audit(req, ok ? 'ok' : 'start_failed', token_ok: true, unit: unit,
                exit_status: status.exitstatus, duration_ms: monotonic_ms - started,
                error: ok ? nil : trunc(err))
          { 'ok' => ok, 'action' => 'switch', 'backend' => backend, 'unit' => unit,
            'exit_status' => status.exitstatus, 'duration_ms' => monotonic_ms - started,
            'code' => code, 'error' => ok ? nil : trunc(err) }
        rescue TimeoutError
          audit(req, 'timeout', token_ok: true, unit: unit)
          error_reply(req, 'timeout', unit: unit)
        rescue StandardError => e
          audit(req, 'spawn_failed', token_ok: true, unit: unit, error: trunc(e.message))
          error_reply(req, 'spawn_failed', unit: unit, error: e.message)
        end

        # Wall-clock guard around the runner call: on timeout, TERM then KILL
        # the pid the runner registered (nil for fakes/lambdas), and raise
        # TimeoutError so callers audit `timeout`.
        def guarded_call(method, *args)
          pid_box = [nil]
          begin
            ActionGuard.call(@guard, pid_box) do
              @runner.call_guarded(method, *args, pid_box: pid_box)
            end
          rescue ActionGuard::TimedOut
            kill_child(pid_box[0])
            raise TimeoutError
          end
        end

        def kill_child(pid)
          return unless pid

          Process.kill('TERM', pid)
          sleep 0.1
          begin
            Process.kill('KILL', pid)
          rescue Errno::ESRCH
            nil
          end
        end

        class TimeoutError < StandardError; end

        # Minimal stdlib guard: run the block on a worker thread and wait on
        # its result with a deadline (no Timeout.after in stdlib Ruby).
        module ActionGuard
          class TimedOut < StandardError
            def initialize; super('action timed out'); end
          end

          def self.call(seconds, _pid_box)
            result = nil
            error = nil
            done = false
            worker = Thread.new do
              begin
                result = yield
              rescue StandardError => e
                error = e
              ensure
                done = true
              end
            end
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
            loop do
              break if done
              break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
              worker.join(0.05)
            end
            raise error if error
            return result if done
            worker.kill
            raise TimedOut.new
          end
        end

        # --- audit ---

        def audit(req, code, token_ok:, unit: nil, exit_status: nil,
                  duration_ms: nil, error: nil)
          entry = {
            'ts' => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%S.%3NZ'),
            'action' => trunc_action(req['action']),
            'backend' => req['backend'].is_a?(String) ? req['backend'][0, 64] : nil,
            'unit' => unit,
            'result' => code == 'ok' ? 'ok' : 'error',
            'code' => code == 'ok' ? nil : code,
            'exit_status' => exit_status,
            'duration_ms' => duration_ms,
            'error' => error,
            'token_ok' => token_ok
          }
          line = JSON.generate(entry)
          @audit_mutex.synchronize do
            begin
              File.open(@audit_path, 'a') { |f| f.puts(line) }
              File.chmod(0o600, @audit_path)
              @audit_recent << entry
              @audit_recent.shift if @audit_recent.size > 10
            rescue StandardError => e
              # audit file unwritable: still mirror to stderr, but say so.
              warn("control audit write failed: #{e.class}: #{e.message}") if @logger
            end
          end
          @logger.puts(line) if @logger
          entry
        end

        # Last 10 parsed audit lines: in-memory ring first (covers the daemon
        # lifetime), then a tail read of the file for entries before startup.
        def recent_entries
          tail = []
          begin
            lines = File.readlines(@audit_path).last(10)
            lines.each do |line|
              begin
                parsed = JSON.parse(line)
                tail << parsed if parsed.is_a?(Hash)
              rescue JSON::ParserError
                nil
              end
            end
          rescue StandardError
            nil
          end
          tail.empty? ? @audit_recent.last(10) : tail
        end

        def trunc_action(action)
          action.is_a?(String) ? action[0, 64] : nil
        end

        def trunc(str)
          return nil if str.nil? || str.empty?

          str[0, 500]
        end

        # Extract a supervisor code carried by a failed runner (W3-T2):
        # SupervisorRunner reports "code=<name>" on stdout; fakes report nil.
        def runner_code(out)
          m = /\Acode=([a-z_]+)\z/.match(out.to_s.strip)
          m && m[1]
        end

        def error_reply(req, code, unit: nil, error: nil)
          { 'ok' => false,
            'action' => trunc_action(req && req['action']),
            'backend' => req && req['backend'].is_a?(String) ? req['backend'][0, 64] : nil,
            'unit' => unit, 'code' => code, 'error' => error }
        end

        def monotonic_ms
          (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000).round
        end

        # --- signals / cleanup ---

        def install_signal_traps
          %w[INT TERM].each do |sig|
            Signal.trap(sig) { Thread.new { stop } }
          end
        end

        def cleanup
          stop
        end

        def cleanup_socket
          File.unlink(@socket_path) if @socket_path && File.socket?(@socket_path)
        rescue Errno::ENOENT
          nil
        end
      end

      # --- CLI entry (exe/citri-server) ---

      USAGE = <<~USAGE
        usage: citri-server <serve|install|remove> [options]

          serve [--conf PATH] [--port N] [--set KEY=VALUE]
              run the monolith: unified router + control daemon (default); paths from the conf.
              port precedence: --port/--set CLI > CITRI_PORT conf > 8080 default.
              --set KEY=VALUE (repeatable) overrides ANY conf key for this invocation;
              a key repeated via --set: last wins. Valid keys: the 7 required + the 6
              optional conf keys (see README).
          install [--user U] [--dir D] [--allowed-host H] [--conf P] [--root R]
              [--service systemd|openrc] [--autoup b1,b2] [--api-key TOK] [--port N]
            render the controller unit/script, provision the daemon token,
            generate the api key when absent (P5-D16), write the 13-key conf
          remove [--root R]           delete the controller unit; keep token and conf
      USAGE

      def self.cli(argv, stdout: $stdout, stderr: $stderr, **opts)
        cmd = argv.shift || 'serve'
        case cmd
        when '--help', '-h'
          stdout.puts(USAGE)
          return 0
        when '--version', '-v'
          stdout.puts(Citri::Dashboard::VERSION)
          return 0
        when 'serve'
          serve(argv, stdout: stdout, stderr: stderr, **opts)
        when 'install'
          install_cmd(argv, stdout: stdout, stderr: stderr)
        when 'remove'
          remove_cmd(argv, stdout: stdout, stderr: stderr)
        else
          stderr.puts(USAGE)
          2
        end
      end

      # Serve paths come from the conf file (D-01), never the environment.
      def self.serve_paths(conf_path = nil)
        conf = Config.load(conf_path)
        { socket_path: conf.fetch('CITRI_SERVER_SOCKET'),
          token_path: conf.fetch('CITRI_SERVER_TOKEN_FILE'),
          audit_path: conf.fetch('CITRI_SERVER_AUDIT_LOG') }
      end

      # The monolith (Phase 5, W2-T4): one process serving the unified router
      # (Citri::Router::Server) on the public port, with the control daemon on
      # its unix socket underneath. The daemon's runner is the SupervisorRunner
      # adapter, so /control/* goes straight to the supervisor — no more
      # dashboard-app delegation, no unix-socket hop.
      def self.serve(argv, stdout:, stderr:, supervisor: nil, handler: nil, server: nil,
                     supervisor_factory: nil, daemon_factory: nil)
        opts, err = parse_options(argv)
        unless err.nil?
          stderr.puts(err)
          stderr.puts(USAGE)
          return 2
        end
        begin
          # P5 hotfix 10: --set KEY=VALUE overrides any conf key for this
          # invocation; port precedence: CLI (--port/--set) > CITRI_PORT > 8080.
          conf = conf_with_overrides(Config.load(opts['conf']), opts['set'])
          port = resolved_port(conf, opts)
          # --port 0 = ephemeral test/dev mode: start, print the port, return.
          async = port.zero?
          paths = { socket_path: conf.fetch('CITRI_SERVER_SOCKET'),
                    token_path: conf.fetch('CITRI_SERVER_TOKEN_FILE'),
                    audit_path: conf.fetch('CITRI_SERVER_AUDIT_LOG') }
          supervisor ||= supervisor_factory&.call(conf) ||
                        SupervisorRunner.new(production_supervisor(conf))
          runner = supervisor.is_a?(SupervisorRunner) ? supervisor : SupervisorRunner.new(supervisor)
          # Manual update (info-update-release): after a successful update reply,
          # the monolith exits (TERM) and systemd Restart=always restarts it with
          # the newly installed gems. Only blocking production mode wires this;
          # --port 0 / ephemeral / test serve never self-kills.
          on_restart = async ? nil : -> { Thread.new { sleep 1; Process.kill('TERM', Process.pid) } }
          daemon = daemon_factory&.call(paths, runner, stderr) ||
                   Daemon.new(socket_path: paths[:socket_path], token_path: paths[:token_path],
                              audit_path: paths[:audit_path], runner: runner, logger: stderr,
                              on_restart: on_restart)
          daemon_thread = Thread.new { daemon.serve_thread }
          wait_for_socket(paths[:socket_path], daemon_thread)
          # P5 hotfix 7 (gpu-box prod crash): the daemon keeps the runner,
          # but the router needs the RAW supervisor — /v1/* calls mounted on
          # it (hotfix 2 pattern: the runner is a wrapper, not the supervisor).
          # The factory branch already yields a raw supervisor; runner.supervisor
          # unwraps the prod fallback, same object either way.
          server ||= build_router(conf, runner.supervisor, paths, handler: handler, conf_path: opts['conf'])
          # Autoup (W3-T3): computed BEFORE any thread so the closure captures
          # the local; started in a thread after the listener is up, so a slow
          # weight load never delays the port. Empty/absent = nothing.
          autoup = conf.fetch('CITRI_AUTOUP_BACKENDS', '').to_s.split(',').map(&:strip).reject(&:empty?)
          autoup_thread = nil
          unless autoup.empty?
            sup = supervisor.respond_to?(:autoup!) ? supervisor : supervisor.supervisor
            names = autoup
            # HF21: autoup! calls logger.warn (and the test fake calls
            # logger.puts); $stderr is an IO without a public warn. Adaptor:
            # both verbs forward to the injected stderr stream.
            log = Object.new
            log.define_singleton_method(:warn) { |msg| stderr.puts(msg) }
            log.define_singleton_method(:puts) { |msg| stderr.puts(msg) }
            autoup_thread = Thread.new { sup.autoup!(names, logger: log) }
            autoup_thread.abort_on_exception = true
          end
          # P5 hotfix 9: bind address derives from CITRI_ALLOWED_HOST (the
          # listening prints show the real bind address, not a 127.0.0.1 literal).
          bind_addr = bind_address(conf)
          if async
            # --port 0 with a conf: ephemeral test/dev mode — start the HTTP
            # server, print the bound port, and return while it runs.
            # No daemon teardown here: the process keeps running (daemon,
            # server and autoup threads stay alive).
            webrick = start_server(server, port, bind_addr)
            stdout.puts("citri-server: listening on http://#{bind_addr}:#{webrick.config[:Port]}")
            return 0
          end
          bind_server(server, port, bind_addr) do |webrick, http_port|
            stdout.puts("citri-server: listening on http://#{bind_addr}:#{http_port}")
            autoup_thread&.join(0.01)
            webrick.start
          end
        rescue Config::Error => e
          stderr.puts("citri-server serve failed: #{e.message}")
          1
        else
          # Blocking mode only: tear the daemon down when serve returns.
          # (The else clause IS the begin value: returning 0 here, not the
          # kill result — serve must exit 0 on a clean blocking run.)
          daemon&.stop
          daemon_thread&.kill
          0
        end
      end

      # P5 hotfix 9 (gpu-box prod crash): serve bound 127.0.0.1 in hardcode
      # while CITRI_ALLOWED_HOST listed external authorities — the server was
      # unreachable through the very hosts it validated. The bind address
      # derives from the conf: ANY non-loopback allowed_host entry binds
      # 0.0.0.0; loopback-only (or absent/empty) keeps 127.0.0.1. Never raises
      # on valid hosts; the Host guard stays the security boundary either way.
      BIND_GUARD = Object.new.extend(RackSupport::HostGuard)

      def self.bind_address(conf)
        entries = conf.fetch('CITRI_ALLOWED_HOST', '').to_s.split(',')
                                             .map(&:strip).reject(&:empty?)
        entries.any? { |entry| !loopback_entry?(entry) } ? '0.0.0.0' : '127.0.0.1'
      end

      # One allowed_host entry: strip an optional :port (bracketed IPv6 keeps
      # it AFTER the closing bracket), strip the brackets, then let
      # HostGuard#loopback? decide (localhost / 127/8 / ::1). Bare IPv6
      # literals (leading ':') are never port-stripped.
      def self.loopback_entry?(entry)
        host = entry.sub(/\]\:[0-9]{1,5}\z/, ']')
        host = host.delete_prefix('[').delete_suffix(']')
        host = host.sub(/:[0-9]{1,5}\z/, '') unless host.start_with?(':')
        BIND_GUARD.loopback?(host)
      end

      # Bind the monolith HTTP server on `address` (see .bind_address).
      # --port 0 = ephemeral (tests): bind a reserved port, then hand the
      # WEBrick server to the block.
      def self.bind_server(server, port, address)
        port ||= Router::Ports.reserve if port.zero?
        Rackup::Handler::WEBrick.run(server, Host: address, Port: port) do |webrick|
          yield webrick, port
        end
      end

      # P5 hotfix 10: merge `--set KEY=VALUE` CLI overrides onto the conf.
      # Any conf key (KEYS + OPTIONAL) may be overridden; an unknown key raises
      # listing the valid ones. Repeated --set for one key: last wins (the
      # parser keeps the last pair, documented in USAGE and README).
      def self.conf_with_overrides(conf, set)
        return conf if set.nil? || set.empty?

        valid = Config::KEYS + Config::OPTIONAL
        set.each_key do |key|
          unless valid.include?(key)
            raise Config::Error, "unknown key #{key} (allowed: #{valid.join(', ')})"
          end
        end
        conf.merge(set)
      end

      # P5 hotfix 10: resolved listen port — CLI (--port) > conf (CITRI_PORT)
      # > 8080 default. Integer 1-65535; 0 stays valid (ephemeral test/dev
      # mode). Anything else raises Config::Error naming the source.
      def self.resolved_port(conf, cli = {})
        if cli['port']
          raw = cli['port'].to_s.strip
          source = '--port'
        else
          raw = conf.fetch('CITRI_PORT', '').to_s.strip
          source = 'CITRI_PORT'
        end
        return 8080 if raw.empty?

        unless /\A\d+\z/.match?(raw) && raw.to_i.between?(0, 65535)
          raise Config::Error, "invalid #{source} value #{raw.inspect}: must be an integer 1-65535 (0 = ephemeral)"
        end
        raw.to_i
      end

      # P5 hotfix: the production supervisor wiring (was an untested stub that
      # crashed serve with NameError and could not spawn). Real OS lambdas,
      # matching the contracts the supervisor tests fake:
      # @spawn.call(argv, io) -> pid, @kill.call(pid, sig),
      # @reap.call(pid) -> true once reaped (probe AND reaper-block),
      # @log_io.call(backend) -> append-only log io.
      # P5 hotfix 5: the `rackup` binstub ships with the `rackup` gem, NOT
      # with `rack` — Gem.bin_path('rack', 'rackup') raises
      # GemNotFoundException. Resolve the rackup gem first; only fall back to
      # `rack`, then to bare 'rackup' (works only if it is on PATH).
      def self.resolve_rackup
        Gem.bin_path('rackup', 'rackup')
      rescue Gem::GemNotFoundException
        Gem.bin_path('rack', 'rackup')
      rescue Gem::GemNotFoundException
        'rackup'
      end

      def self.production_supervisor(conf)
        # Under systemd with user-local gems `rackup` is not on PATH: resolve
        # the real binstub and substitute it for engine_argv's argv[0].
        rackup_bin = resolve_rackup
        spawn = lambda do |argv, io|
          argv = [rackup_bin, *argv[1..]] if argv[0] == 'rackup'
          Process.spawn(*argv, out: io, err: io)
        end
        kill = ->(pid, sig) {
          begin
            Process.kill(sig, pid)
          rescue Errno::ESRCH
            nil # already gone: the reaper thread (or a prior reap) won
          end
        }
        # One lambda, two usages (P5-D13): child_dead?'s non-blocking probe
        # and the reaper thread's blocking wait. The Supervisor contract is
        # "reap.call(pid) == true once the child died"; a live pid must
        # therefore answer false WITHOUT blocking the probe. ECHILD means
        # "already reaped" (the probe or a previous reap won the race), so it
        # must report true or the reaper thread raises. Verified on ruby:3.3.
        reap = ->(pid) {
          begin
            Process.waitpid2(pid, Process::WNOHANG) ? true : false
          rescue Errno::ECHILD
            true
          rescue Errno::ESRCH
            true # never our child or fully gone: dead for our purposes
          end
        }
        log_io = ->(backend) {
          dir = File.join(conf.fetch('CITRI_DIR'), 'logs')
          FileUtils.mkdir_p(dir)
          File.open(File.join(dir, "engine-#{backend}.log"), 'a')
        }
        Router::Supervisor.new(
          catalog: Router::Catalog.discover(Config.config_dir(conf)),
          spawn: spawn, kill: kill, reap: reap, log_io: log_io,
          sleep: ->(s) { sleep(s) }, clock: -> { Time.now.to_i }
        )
      end

      # Start the HTTP server on a background thread; returns the running
      # WEBrick server (config[:Port] is the actual bound port).
      def self.start_server(server, port, address)
        port = Router::Ports.reserve if port.zero?
        webrick = Rackup::Handler::WEBrick::Server.new(
          server, Port: port, BindAddress: address,
          Logger: WEBrick::Log.new(File::NULL), AccessLog: []
        )
        Thread.new { webrick.start }
        webrick
      end

      # Wait until the daemon's unix socket appears (or the thread dies without
      # creating it). Socket-first: serve_thread creates the socket before it
      # finishes, so a dead thread with the socket present is a success.
      def self.wait_for_socket(path, thread)
        200.times do
          return true if File.socket?(path)
          return false if thread && !thread.alive?

          sleep 0.01
        end
        false
      end

      # The router app wired from the conf. The api key is read HERE and
      # passed as a parameter — never ENV inside lib/ (Phase-4 NoEnvTest gate).
      # HF14: conf_path feeds the settings writer — PUT /control/settings
      # flips the runtime flags and rewrites the conf key in place (clean
      # Config::Error refusal when the process lacks write rights).
      def self.build_router(conf, supervisor, paths, handler: nil, conf_path: nil)
        dashboard = Citri::Dashboard::Proxy.new(
          publisher_url: conf.fetch('CITRI_PUBLISHER_URL'),
          allowed_host: conf.fetch('CITRI_ALLOWED_HOST')
        )
        handler ||= Bridge.new(socket_path: paths[:socket_path],
                                     token_path: paths[:token_path], logger: $stderr,
                                     action_timeout: UPDATE_TIMEOUT + 60)
        session = Citri::Router::Session.new(token: conf.fetch('CITRI_API_KEY', '').to_s,
                                             clock: -> { Time.now.to_i })
        catalog = Citri::Router::Catalog.discover(Config.config_dir(conf))
        persist = if conf_path
                  ->(flags) {
                    Config.set_key(conf_path, 'CITRI_BUSY_STRICT', flags[:busy_strict] ? 'true' : 'false')
                    Config.set_key(conf_path, 'CITRI_AUTO_SWITCH', flags[:auto_switch] ? 'true' : 'false')
                  }
        end
        Citri::Router::Server.new(catalog: catalog, supervisor: supervisor, dashboard: dashboard,
                                   server_handler: handler, session: session,
                                   allowed_host: conf.fetch('CITRI_ALLOWED_HOST'),
                                   busy_strict: conf.fetch('CITRI_BUSY_STRICT', 'false').to_s == 'true',
                                   auto_switch: Config.truthy?(conf.fetch('CITRI_AUTO_SWITCH', '')),
                                   settings_persist: persist)
      end

      # Runner adapter (Phase 5, W2-T4; W3-T2): the daemon keeps its protocol
      # and its vocabulary (state: active|activating|inactive|failed); the
      # supervisor's states are translated here. apply maps onto supervisor
      # calls and carries the supervisor code (engine_exited, port_exhausted,
      # ...) on the failed reply.
      class SupervisorRunner
        def initialize(supervisor)
          @supervisor = supervisor
        end

        # Exposed so serve's autoup branch can reach the real supervisor
        # (P5 hotfix2: production serve passes a SupervisorRunner here).
        attr_reader :supervisor

        def is_active(unit)
          state_of(@supervisor.status(backend_of(unit)))
        end

        def apply(action, unit)
          backend = backend_of(unit)
          reply = @supervisor.public_send(action, backend)
          return [nil, '', status_ok] if reply.is_a?(Hash) && reply[:ok]

          code = reply.is_a?(Hash) ? reply[:code] : nil
          # "code=<name>" first: the daemon extracts it into the reply code
          # (W3-T2, simple_action/runner_code).
          ["code=#{code || 'unknown'}", '', status_fail]
        end

        # Daemon resets a failed unit before starting it: the supervisor has no
        # reset — a failed engine can be started again directly (P5-D13).
        def reset_failed(_unit); end

        def call_guarded(method, *args, pid_box: nil)
          public_send(method, *args)
        end

        private

        def state_of(entry)
          return 'inactive' unless entry

          case entry[:state]
          when 'ready' then 'active'
          when 'starting', 'restarting' then 'activating'
          when 'failed' then 'failed'
          else 'inactive'
          end
        end

        def backend_of(unit)
          BACKENDS.key(unit) || unit
        end

        def status_ok
          @status_ok ||= Struct.new(:exitstatus, :success?).new(0, true)
        end

        def status_fail
          @status_fail ||= Struct.new(:exitstatus, :success?).new(1, false)
        end
      end

      # HTTP-side control handler (W2-T4): one request -> one daemon reply over
      # the unix socket, same protocol as the dashboard proxy used to speak.
      # ponytail: a socket hop per control request; the direct SupervisorRunner
      # path is the upgrade when the hop ever matters.
      class Bridge
        def initialize(socket_path:, token_path:, logger: $stderr, action_timeout: ACTION_TIMEOUT)
          @socket_path = socket_path
          @token_path = token_path
          @logger = logger
          @action_timeout = action_timeout
        end

        def call(action, backend, confirm = nil)
          request = { 'action' => action, 'token' => read_token }
          request['backend'] = backend if backend.is_a?(String)
          request['confirm'] = confirm unless confirm.nil?
          reply, timed_out = exchange(request)
          # P5 hotfix 8: a read deadline is reported as `timeout`, never the
          # generic `unknown_error` that masked the cause in prod.
          return { 'ok' => false, 'code' => timed_out ? 'timeout' : 'unknown_error' } if reply.nil?

          reply
        end

        private

        def read_token
          return nil unless File.file?(@token_path)

          File.read(@token_path).strip
        end

        def exchange(request)
          timed_out = false
          conn = UNIXSocket.new(@socket_path)
          conn.write("#{JSON.generate(request)}\n")
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @action_timeout
          line = +''
          while !line.end_with?("\n")
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            break unless remaining > 0 && conn.wait_readable([remaining, 0.05].min)

            chunk = conn.readpartial(4096)
            raise BridgeError, 'daemon closed without a full reply' if chunk.nil?
            line << chunk
          end
          raise BridgeError, 'daemon reply timed out' unless line.end_with?("\n")

          parsed = JSON.parse(line.chomp)
          [parsed.is_a?(Hash) ? parsed : nil, false]
        rescue BridgeError => e
          [nil, e.message.end_with?('timed out')]
        rescue SystemCallError, IOError, EOFError, JSON::ParserError
          [nil, false]
        ensure
          conn&.close
        end
      end

      class BridgeError < StandardError; end

      # Parse --key value options; returns [hash, error_message].
      def self.parse_options(argv)
        opts = {}
        until argv.empty?
          arg = argv.shift
          unless arg.start_with?('--') && argv.any?
            return [nil, "expected a value after #{arg}"]
          end
          key = arg[2..]
          value = argv.shift
          # P5 hotfix 10: --set KEY=VALUE (repeatable; a repeated key: last
          # wins). Collected into a hash for conf_with_overrides.
          if key == 'set'
            unless value.include?('=')
              return [nil, 'expected --set KEY=VALUE']
            end
            name, val = value.split('=', 2)
            (opts['set'] ||= {})[name] = val
          else
            opts[key] = value
          end
        end
        [opts, nil]
      end

      def self.install_cmd(argv, stdout:, stderr:)
        opts, err = parse_options(argv)
        unless err.nil?
          stderr.puts(err)
          stderr.puts(USAGE)
          return 2
        end
        root = opts['root'] || '/'
        if Process.euid != 0 && root == '/'
          stderr.puts('install must run as root (use --root for a test prefix)')
          return 1
        end
        allowed_host = opts['allowed-host']
        unless allowed_host
          stderr.puts('--allowed-host is required')
          stderr.puts(USAGE)
          return 2
        end
        # The invoking user (SUDO_USER when the installer was escalated);
        # Etc.getlogin only as a last resort (containers have no tty/login).
        user = opts['user'] || ENV['SUDO_USER'] || ENV['USER'] || login_name
        dir = opts['dir'] || Dir.pwd
        begin
          # HF11: parse_options stores flags VERBATIM with their dash — the
          # lookup is 'api-key' (same class as 'allowed-host' above). It used
          # to read opts['api_key'], so `install --api-key TOK` was silently
          # ignored and install always generated a fresh key.
          install(user: user, dir: dir, allowed_host: allowed_host, root: root,
                  conf_path: opts['conf'], service: opts['service'] || 'systemd',
                  autoup: opts['autoup'], api_key: opts['api-key'], port: opts['port'])
        rescue Error => e
          stderr.puts("citri-server install failed: #{e.message}")
          return 1
        end
        0
      end

      def self.login_name
        Etc.getlogin
      rescue StandardError
        ENV['USER'] || 'root'
      end

      def self.remove_cmd(argv, stdout:, stderr:)
        opts, err = parse_options(argv)
        unless err.nil?
          stderr.puts(err)
          stderr.puts(USAGE)
          return 2
        end
        root = opts['root'] || '/'
        if Process.euid != 0 && root == '/'
          stderr.puts('remove must run as root (use --root for a test prefix)')
          return 1
        end
        remove(root: root)
        0
      end

      # --- installer (W3-T2, Phase 5) ---

      TEMPLATE_DIR = File.expand_path('templates', __dir__).freeze
      SERVICES = %w[systemd openrc].freeze
      # The single controller unit/script (W3-T2): engine runs are internal to
      # the router (Supervisor), so no engine units, no control daemon unit,
      # no privileged drop-ins — the controller process is the whole service.
      CONTROLLER_UNIT = 'citri-server'

      # Render one template with %{} substitution; abort on any leftover placeholder.
      def self.render_template(name, values)
        # P5 hotfix 3: explicit UTF-8 — templates carry a UTF-8 em-dash.
        text = File.read(File.join(TEMPLATE_DIR, name), mode: 'r:UTF-8')
        values.each { |key, val| text = text.gsub("%{#{key}}", val.to_s) }
        if text.include?('%{')
          raise Error, "template #{name} has unsubstituted placeholders"
        end
        text
      end

      def self.install(user:, dir:, allowed_host:, root: '/',
                       socket: '/run/citri-server/control.sock',
                       token_file: nil, audit_log: '/var/lib/citri-server/audit.jsonl',
                       conf_path: nil, service: 'systemd', autoup: nil, api_key: nil, port: nil)
        unless SERVICES.include?(service)
          raise Error, "--service must be one of #{SERVICES.join(', ')}"
        end
        # P5 hotfix 10: the port lives in the conf (CITRI_PORT), never a unit
        # flag — the rendered unit stays conf-driven.
        unless port.nil? || (port.to_s.match?(/\A\d+\z/) && port.to_i.between?(1, 65535))
          raise Error, "invalid CITRI_PORT #{port.inspect}: must be an integer 1-65535"
        end
        # Dir.home(user) raises for unknown users (containers); fall back to
        # ~ so a test prefix or an out-of-band token path still works.
        # cfg-dir hotfix: home is resolved once; defaults live in
        # ~/.config/citri-server (server.conf, token, config_*.ru).
        home = begin
          Dir.home(user)
        rescue ArgumentError
          Dir.home
        end
        token_file ||= File.join(Config.default_dir(home), 'token')
        conf_path ||= File.join(Config.default_dir(home), 'server.conf')
        values = { user: user, dir: dir, allowed_host: allowed_host, socket: socket,
                   token_file: token_file, audit_log: audit_log }

        # P5 hotfix 4 (gpu-box prod): derive the real gem location at
        # install time. The gem can be user-local (~/.local/share/gem/ruby/3.4),
        # so there is no /usr/bin/citri-server binstub, and systemd runs the
        # unit with a clean env — no GEM vars. In tests the gem is not
        # installed, so the spec lookup is nil and Gem.dir keeps it stable.
        spec = Gem.loaded_specs['citri-server']
        gem_base = spec ? File.dirname(File.dirname(spec.full_gem_path)) : Gem.dir
        values[:gem_home] = gem_base
        values[:bin_path] = File.join(gem_base, 'bin', 'citri-server')
        values[:ruby_bin] = RbConfig.ruby

        # API key (P5-D16, HF11 renamed from bearer token): preserved when
        # already present (option or existing conf), generated when absent —
        # printed exactly once.
        existing = nil
        if File.file?(conf_path)
          begin
            existing = Config.load(conf_path)['CITRI_API_KEY'].to_s
          rescue Config::Error
            # Legacy conf (pre-rename CITRI_CONTROL_* keys) or a hand-broken
            # file: the new parser rejects it, but the API key inside is still
            # the live credential — salvage it before regenerating the conf,
            # never silently rotate it out from under working clients.
            existing = File.foreach(conf_path)
                          .map { |l| l[/\ACITRI_API_KEY='?(.*?)'?\s*\z/, 1] }
                          .compact.first.to_s
          end
        end
        generated = nil
        if api_key && !api_key.empty?
          key_value = api_key
        elsif existing && !existing.empty?
          key_value = existing
        else
          key_value = SecureRandom.hex(16)
          generated = key_value
        end

        # Token: create 0600 only if missing; never overwrite.
        unless File.file?(token_file)
          FileUtils.mkdir_p(File.dirname(token_file))
          File.write(token_file, SecureRandom.hex(32))
          File.chmod(0o600, token_file)
        end
        ensure_token_owned(token_file, user)

        # The controller unit only (W3-T2): systemd .service or openrc script.
        unit_name = service == 'systemd' ? "#{CONTROLLER_UNIT}.service" : CONTROLLER_UNIT
        unit_dir = service == 'systemd' ? File.join(root, 'etc', 'systemd', 'system')
                                        : File.join(root, 'etc', 'init.d')
        unit_path = File.join(unit_dir, unit_name)
        unit = render_template(service == 'systemd' ? 'citri-server.service' : 'citri-server.openrc', values)
        FileUtils.mkdir_p(unit_dir)
        File.write(unit_path, unit)
        File.chmod(0o644, unit_path)

        # gpu-box incident 2026-12-26: install writes CITRI_SERVER_AUDIT_LOG
        # (default /var/lib/citri-server/audit.jsonl) but never created the
        # parent dir, so the daemon (unprivileged) hit ENOENT on every audit
        # write and lost history. Create it alongside the unit, owned by the
        # install user.
        audit_dir = File.dirname(audit_log)
        FileUtils.mkdir_p(audit_dir)
        best_effort_chown(audit_dir, user)

        # Conf (D-05): rendered from the same values as the templates; a value
        # with a quote or newline would source differently than it parses, so
        # reject before writing anything. Written after the unit + token: a
        # failed install leaves no half-conf.
        conf_values = { 'CITRI_USER' => values[:user], 'CITRI_DIR' => values[:dir],
                        'CITRI_ALLOWED_HOST' => values[:allowed_host],
                        'CITRI_PUBLISHER_URL' => 'http://127.0.0.1:8080',
                        'CITRI_SERVER_SOCKET' => values[:socket],
                        'CITRI_SERVER_TOKEN_FILE' => values[:token_file],
                        'CITRI_SERVER_AUDIT_LOG' => values[:audit_log],
                        'CITRI_AUTOUP_BACKENDS' => autoup.to_s,
                        'CITRI_API_KEY' => key_value,
                        'CITRI_BUSY_STRICT' => '',
                        'CITRI_AUTO_SWITCH' => '',
                        'CITRI_PORT' => port.to_s,
                        'CITRI_CONFIG_DIR' => Config.default_dir(home) }
        conf_values.each do |key, val|
          if val.to_s.match?(/['\r\n]/)
            raise Error, "conf value for #{key} contains a quote or newline - cannot be written safely"
          end
        end
        conf_text = +<<~HEADER
          # citri-server server.conf — generated by `citri-server install`.
          # Read by citri-server (Ruby); bash launchers source it too.
          # CITRI_SERVER_TOKEN_FILE is the daemon token's path, never the value;
          # CITRI_API_KEY is the one inline credential (P5-D7/R-21).
        HEADER
        # 13 keys in generated-file order: the 7 required, then the 6 optional
        # (W3-T1 order matters — Config::KEYS + Config::OPTIONAL).
        (Config::KEYS + Config::OPTIONAL).each { |key| conf_text << "#{key}='#{conf_values.fetch(key)}'\n" }
        FileUtils.mkdir_p(File.dirname(conf_path))
        File.write(conf_path, conf_text)
        File.chmod(0o644, conf_path)
        best_effort_chown(conf_path, user)

        # cfg-dir hotfix: seed the config dir with the stock examples/config_*.ru
        # templates — copy-only, NEVER clobber an existing (prod-edited) .ru.
        config_dir = Config.config_dir(conf_values)
        templates = Dir[File.join(dir, 'examples', 'config_*.ru')].sort
        unless templates.empty?
          FileUtils.mkdir_p(config_dir)
          templates.each do |src|
            dest = File.join(config_dir, File.basename(src))
            unless File.exist?(dest)
              FileUtils.cp(src, dest)
              File.chmod(0o644, dest)
            end
          end
        end

        puts "citri-server installed: #{unit_name} (#{service})."
        puts "  enable + start it with your init system (#{service}), then open the dashboard"
        puts '  engines start from the dashboard Controls tab (CITRI_AUTOUP_BACKENDS autostarts them)'
        puts "api key (CITRI_API_KEY): #{generated}" if generated
        true
      end

      def self.remove(root: '/')
        removed = 0
        # The controller unit only (W3-T2): engine runs are internal, the
        # control daemon and privileged drop-ins are gone. Token + conf are kept.
        ['citri-server.service', 'citri-server'].each do |name|
          %w[systemd/system init.d].each do |sub|
            path = File.join(root, 'etc', sub, name)
            if File.file?(path)
              File.unlink(path)
              removed += 1
            end
          end
        end
        puts "citri-server removed (#{removed} files). Token and conf kept."
        removed
      end

      # Incident 2026-12-23: an escalated `citri-server install` created the
      # token owned by root, so the %user%-running dashboard got EACCES. When
      # running as root, hand the token and its directory to the target user.
      # Best-effort: skip if
      # the named user does not exist (containers) or chown is refused.
      def self.ensure_token_owned(token_file, user)
        return unless Process.euid == 0
        uid, gid = begin
          pw = Etc.getpwnam(user)
          [pw.uid, pw.gid]
        rescue ArgumentError
          nil
        end
        return unless uid
        File.chown(uid, gid, token_file)
        begin
          File.chown(uid, gid, File.dirname(token_file))
        rescue StandardError
          nil
        end
      end

      # Best-effort chown of the conf to the install user (D-10): never aborts
      # the install (unknown user in containers, chown refused under prefixes).
      def self.best_effort_chown(path, user)
        return unless Process.euid == 0
        pw = Etc.getpwnam(user)
        File.chown(pw.uid, pw.gid, path)
      rescue ArgumentError, Errno::EPERM, Errno::ENOENT
        warn("citri-server: could not chown #{path} to #{user} - continuing")
      end
    end
  end
end
