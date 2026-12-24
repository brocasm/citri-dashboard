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
require 'citri/router'
require 'rackup'
require 'rackup/handler/webrick'

module Citri
  module Dashboard
    # Control daemon (Phase 2, Wave 3): newline-delimited JSON over a 0600
    # unix socket, sudoers-restricted systemctl calls, JSONL audit log.
    # Stdlib only. Everything is injectable for tests (runner, guard, logger,
    # sudoers validator).
    module Control
      BACKENDS = { 'qwen4' => 'citri-qwen4.service', 'muse' => 'citri-muse.service' }.freeze
      ACTIONS = %w[status start stop restart switch].freeze
      MUTATING = %w[start stop restart switch].freeze
      CONFIRM_REQUIRED = %w[stop restart switch].freeze
      SYSTEMCTL = '/usr/bin/systemctl'
      SUDO = '/usr/bin/sudo'
      MAX_LINE = 4096
      CODES = %w[invalid_request invalid_action invalid_backend bad_token busy timeout
                 spawn_failed stop_failed start_failed unknown_error].freeze
      AUDIT_KEYS = %w[ts action backend unit result code exit_status duration_ms error token_ok].freeze

      class Error < StandardError
        attr_reader :exit_status

        def initialize(message, exit_status: nil)
          super(message)
          @exit_status = exit_status
        end
      end

      # Resolves the privileged binaries once at startup; fail fast if the
      # paths do not match the sudoers drop-in.
      def self.resolve_binaries!
        [SYSTEMCTL, SUDO].each do |path|
          next if File.executable?(path)

          raise Error, "#{path} not executable - fix the sudoers/unit template or install systemctl/sudo"
        end
      end

      # Runs the allowlisted systemctl commands. Array argv only, absolute
      # paths, `sudo -n` always. is_active needs no sudo (read-only).
      class SystemctlRunner
        def initialize(systemctl: SYSTEMCTL, sudo: SUDO)
          @systemctl = systemctl
          @sudo = sudo
        end

        def is_active(unit)
          _out, _err, status = Open3.capture3(@systemctl, 'is-active', unit)
          # Non-zero exit is normal for inactive/failed; stdout carries the state.
          _out.to_s.strip
        end

        def apply(action, unit)
          Open3.capture3(@sudo, '-n', @systemctl, action, unit)
        end

        def reset_failed(unit)
          Open3.capture3(@sudo, '-n', @systemctl, 'reset-failed', unit)
        end

        # Guarded variant for the daemon: spawn the sudo child ourselves so the
        # child pid is known and can be TERM/KILLed when the action guard fires.
        # Returns [stdout, stderr, status] like capture3.
        def call_guarded(method, *args, pid_box: nil)
          argv = case method
                 when :apply then [@sudo, '-n', @systemctl, *args]
                 when :reset_failed then [@sudo, '-n', @systemctl, 'reset-failed', *args]
                 else return public_send(method, *args)
                 end
          out_r, out_w = IO.pipe
          err_r, err_w = IO.pipe
          pid = Process.spawn(*argv, out: out_w, err: err_w)
          pid_box[0] = pid if pid_box
          out_w.close
          err_w.close
          # Drain both pipes concurrently (select) so a child writing heavily
          # to either stream can never block on a full buffer.
          out = +''
          err = +''
          pending = [out_r, err_r]
          until pending.empty?
            readable, _w, _e = IO.select(pending)
            next unless readable

            readable.each do |io|
              begin
                chunk = io.read_nonblock(4096)
                (io.equal?(out_r) ? out : err) << chunk
              rescue IO::WaitReadable
                nil
              rescue EOFError, IOError
                pending.delete(io)
              end
            end
          end
          out_r.close
          err_r.close
          _, status = Process.wait2(pid)
          [out, err, status]
        end
      end

      class Daemon
        def initialize(socket_path:, token_path:, audit_path:, runner: nil,
                     logger: $stderr, guard: 25, sudoers_validator: nil)
          @socket_path = socket_path
          @token_path = token_path
          @audit_path = audit_path
          @runner = runner || SystemctlRunner.new
          @logger = logger
          @guard = guard
          @sudoers_validator = sudoers_validator
          @mutex = Mutex.new
          @audit_mutex = Mutex.new
          @audit_recent = []
          @server = nil
          @running = false
        end

        def run
          validate_token_file!
          Control.resolve_binaries!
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
          if action != 'status' && !(backend.is_a?(String) && BACKENDS.key?(backend))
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
            run_mutating_action(req, action, backend)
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
          audit(req, ok ? 'ok' : "#{action}_failed", token_ok: true,
                unit: unit, exit_status: exit_status, duration_ms: duration,
                error: trunc(err))
          { 'ok' => ok, 'action' => action, 'backend' => backend, 'unit' => unit,
            'exit_status' => exit_status, 'duration_ms' => duration,
            'code' => ok ? nil : "#{action}_failed", 'error' => ok ? nil : trunc(err) }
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
          audit(req, ok ? 'ok' : 'start_failed', token_ok: true, unit: unit,
                exit_status: status.exitstatus, duration_ms: monotonic_ms - started,
                error: ok ? nil : trunc(err))
          { 'ok' => ok, 'action' => 'switch', 'backend' => backend, 'unit' => unit,
            'exit_status' => status.exitstatus, 'duration_ms' => monotonic_ms - started,
            'code' => ok ? nil : 'start_failed', 'error' => ok ? nil : trunc(err) }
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

      # --- CLI entry (exe/citri-control) ---

      USAGE = <<~USAGE
        usage: citri-control <serve|install|remove> [options]

          serve [--conf PATH] [--port N]   run the monolith: unified router + control daemon (default); paths from the conf
          install [--user U] [--dir D] [--allowed-host H] [--conf P] [--root R]
            render the unit + sudoers templates, provision the token and the conf
          remove [--root R]           disable units, delete the five files, keep the token and conf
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
        { socket_path: conf.fetch('CITRI_CONTROL_SOCKET'),
          token_path: conf.fetch('CITRI_CONTROL_TOKEN_FILE'),
          audit_path: conf.fetch('CITRI_CONTROL_AUDIT_LOG') }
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
        port = opts.fetch('port', '8080').to_i
        # --port 0 = ephemeral test/dev mode: start, print the port, return.
        async = port.zero?
        begin
          conf = Config.load(opts['conf'])
          paths = { socket_path: conf.fetch('CITRI_CONTROL_SOCKET'),
                    token_path: conf.fetch('CITRI_CONTROL_TOKEN_FILE'),
                    audit_path: conf.fetch('CITRI_CONTROL_AUDIT_LOG') }
          supervisor ||= supervisor_factory&.call(conf) ||
                        SupervisorRunner.new(Router::Supervisor.new(
                          catalog: Catalog.discover(conf.fetch('CITRI_DIR')),
                          spawn: ->(*) { raise 'no engine spawner wired' }, kill: ->(*) {},
                          reap: ->(*) { false }, log_io: nil, sleep: ->(s) { sleep(s) },
                          clock: -> { Time.now.to_i }
                        ))
          runner = supervisor.is_a?(SupervisorRunner) ? supervisor : SupervisorRunner.new(supervisor)
          daemon = daemon_factory&.call(paths, runner, stderr) ||
                   Daemon.new(socket_path: paths[:socket_path], token_path: paths[:token_path],
                              audit_path: paths[:audit_path], runner: runner, logger: stderr)
          daemon_thread = Thread.new { daemon.serve_thread }
          wait_for_socket(paths[:socket_path], daemon_thread)
          server ||= build_router(conf, supervisor, paths, handler: handler)
          if async
            # --port 0 with a conf: ephemeral test/dev mode — start the HTTP
            # server, print the bound port, and return while it runs.
            webrick = start_server(server, port)
            stdout.puts("citri-server: listening on http://127.0.0.1:#{webrick.config[:Port]}")
            return 0
          end
          bind_server(server, port) do |webrick, http_port|
            stdout.puts("citri-server: listening on http://127.0.0.1:#{http_port}")
            webrick.start
          end
          0
        rescue Config::Error => e
          stderr.puts("citri-control serve failed: #{e.message}")
          1
        ensure
          daemon&.stop unless async
          daemon_thread&.kill unless async
        end
      end

      # Bind the monolith HTTP server. --port 0 = ephemeral (tests): bind a
      # reserved port, then hand the WEBrick server to the block.
      def self.bind_server(server, port)
        port ||= Router::Ports.reserve if port.zero?
        Rackup::Handler::WEBrick.run(server, Host: '127.0.0.1', Port: port) do |webrick|
          yield webrick, port
        end
      end

      # Start the HTTP server on a background thread; returns the running
      # WEBrick server (config[:Port] is the actual bound port).
      def self.start_server(server, port)
        port = Router::Ports.reserve if port.zero?
        webrick = Rackup::Handler::WEBrick::Server.new(
          server, Port: port, BindAddress: '127.0.0.1',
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

      # The router app wired from the conf. The bearer token is read HERE and
      # passed as a parameter — never ENV inside lib/ (Phase-4 NoEnvTest gate).
      def self.build_router(conf, supervisor, paths, handler: nil)
        dashboard = Citri::Dashboard::Proxy.new(
          publisher_url: conf.fetch('CITRI_PUBLISHER_URL'),
          allowed_host: conf.fetch('CITRI_ALLOWED_HOST')
        )
        handler ||= DaemonBridge.new(socket_path: paths[:socket_path],
                                     token_path: paths[:token_path], logger: $stderr)
        session = Citri::Router::Session.new(token: conf.fetch('CITRI_BEARER_TOKEN', '').to_s,
                                             clock: -> { Time.now.to_i })
        catalog = Citri::Router::Catalog.discover(conf.fetch('CITRI_DIR'))
        Citri::Router::Server.new(catalog: catalog, supervisor: supervisor, dashboard: dashboard,
                                  control: handler, session: session,
                                  allowed_host: conf.fetch('CITRI_ALLOWED_HOST'),
                                   busy_strict: conf.fetch('CITRI_BUSY_STRICT', 'false').to_s == 'true')
      end

      # Runner adapter (Phase 5, W2-T4): the daemon keeps its protocol and its
      # vocabulary (state: active|activating|inactive|failed); the supervisor's
      # states are translated here. apply maps onto supervisor calls.
      class SupervisorRunner
        def initialize(supervisor)
          @supervisor = supervisor
        end

        def is_active(unit)
          state_of(@supervisor.status(backend_of(unit)))
        end

        def apply(action, unit)
          backend = backend_of(unit)
          reply = @supervisor.public_send(action, backend)
          return [nil, '', status_ok] if reply.is_a?(Hash) && reply[:ok]

          code = reply.is_a?(Hash) ? reply[:code] : nil
          ["#{action} #{unit} failed: #{code || 'unknown'}", '', status_fail]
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
      class DaemonBridge
        def initialize(socket_path:, token_path:, logger: $stderr, action_timeout: 30)
          @socket_path = socket_path
          @token_path = token_path
          @logger = logger
          @action_timeout = action_timeout
        end

        def call(action, backend, confirm = nil)
          request = { 'action' => action, 'token' => read_token }
          request['backend'] = backend if backend.is_a?(String)
          request['confirm'] = confirm unless confirm.nil?
          reply = exchange(request)
          return { 'ok' => false, 'code' => 'unknown_error' } if reply.nil?

          reply
        end

        private

        def read_token
          return nil unless File.file?(@token_path)

          File.read(@token_path).strip
        end

        def exchange(request)
          conn = UNIXSocket.new(@socket_path)
          conn.write("#{JSON.generate(request)}\n")
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @action_timeout
          line = +''
          while !line.end_with?("\n")
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            break unless remaining > 0 && conn.wait_readable([remaining, 0.05].min)

            chunk = conn.readpartial(4096)
            raise DaemonBridgeError, 'daemon closed without a full reply' if chunk.nil?
            line << chunk
          end
          raise DaemonBridgeError, 'daemon reply timed out' unless line.end_with?("\n")

          parsed = JSON.parse(line.chomp)
          parsed.is_a?(Hash) ? parsed : nil
        rescue DaemonBridgeError, SystemCallError, IOError, EOFError, JSON::ParserError
          nil
        ensure
          conn&.close
        end
      end

      class DaemonBridgeError < StandardError; end

      # Parse --key value options; returns [hash, error_message].
      def self.parse_options(argv)
        opts = {}
        until argv.empty?
          arg = argv.shift
          unless arg.start_with?('--') && argv.any?
            return [nil, "expected a value after #{arg}"]
          end
          opts[arg[2..]] = argv.shift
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
        # SUDO_USER when run under sudo, else the invoking user; Etc.getlogin
        # only as a last resort (fails in containers without a tty/login).
        user = opts['user'] || ENV['SUDO_USER'] || ENV['USER'] || login_name
        dir = opts['dir'] || Dir.pwd
        begin
          install(user: user, dir: dir, allowed_host: allowed_host, root: root,
                  conf_path: opts['conf'])
        rescue Error => e
          stderr.puts("citri-control install failed: #{e.message}")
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

      # --- installer (W3-T4) ---

      TEMPLATE_DIR = File.expand_path('templates', __dir__).freeze
      UNIT_FILES = %w[citri-qwen4.service citri-muse.service citri-server.service citri-control.service].freeze

      # Render one template with %{} substitution; abort on any leftover placeholder.
      def self.render_template(name, values)
        text = File.read(File.join(TEMPLATE_DIR, name))
        values.each { |key, val| text = text.gsub("%{#{key}}", val.to_s) }
        if text.include?('%{')
          raise Error, "template #{name} has unsubstituted placeholders"
        end
        text
      end

      def self.install(user:, dir:, allowed_host:, root: '/',
                       socket: '/run/citri-control/control.sock',
                       token_file: nil, audit_log: '/var/lib/citri-control/audit.jsonl',
                       conf_path: nil, engine_exec: nil,
                       sudoers_validator: nil, runner: nil)
        # Dir.home(user) raises for unknown users (containers); fall back to
        # ~ so a test prefix or an out-of-band token path still works.
        token_file ||= begin
          File.join(Dir.home(user), '.config', 'citri-control', 'token')
        rescue ArgumentError
          File.join(Dir.home, '.config', 'citri-control', 'token')
        end
        conf_path ||= begin
          File.join(Dir.home(user), '.config', 'citri-control', 'install.conf')
        rescue ArgumentError
          File.join(Dir.home, '.config', 'citri-control', 'install.conf')
        end
        engine_exec ||= File.join(dir, 'examples', 'run_citri.sh')
        values = { user: user, dir: dir, allowed_host: allowed_host, socket: socket,
                   token_file: token_file, audit_log: audit_log, engine_exec: engine_exec }

        render = lambda do |name|
          Control.render_template(name, values)
        end

        sudoers = render.call('citri-control.sudoers')
        units = UNIT_FILES.to_h { |f| [f, render.call(f)] }

        # Validate sudoers BEFORE writing anything.
        validator = sudoers_validator || method(:default_sudoers_validator)
        begin
          ok = validator.call(sudoers)
        rescue StandardError => e
          raise Error, "visudo validation failed: #{e.message}"
        end
        unless ok
          raise Error, 'visudo rejected the generated sudoers file - nothing was written'
        end

        # Token: create 0600 only if missing; never overwrite.
        unless File.file?(token_file)
          FileUtils.mkdir_p(File.dirname(token_file))
          File.write(token_file, SecureRandom.hex(32))
          File.chmod(0o600, token_file)
        end
        ensure_token_owned(token_file, user)

        units.each do |name, text|
          path = File.join(root, 'etc', 'systemd', 'system', name)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, text)
          File.chmod(0o644, path)
        end

        sudoers_path = File.join(root, 'etc', 'sudoers.d', 'citri-control')
        FileUtils.mkdir_p(File.dirname(sudoers_path))
        File.write(sudoers_path, sudoers)
        File.chmod(0o440, sudoers_path)

        # Conf (D-05): rendered from the same values as the templates; a value
        # with a quote or newline would source differently than it parses, so
        # reject before writing anything. Written after sudoers + token, before
        # reload_units: a failed install leaves no half-conf.
        conf_values = { 'CITRI_USER' => values[:user], 'CITRI_DIR' => values[:dir],
                        'CITRI_ALLOWED_HOST' => values[:allowed_host],
                        'CITRI_PUBLISHER_URL' => 'http://127.0.0.1:8080',
                        'CITRI_CONTROL_SOCKET' => values[:socket],
                        'CITRI_CONTROL_TOKEN_FILE' => values[:token_file],
                        'CITRI_CONTROL_AUDIT_LOG' => values[:audit_log] }
        conf_values.each do |key, val|
          if val.to_s.match?(/['\r\n]/)
            raise Error, "conf value for #{key} contains a quote or newline - cannot be written safely"
          end
        end
        conf_text = +<<~HEADER
          # citri-control install.conf — generated by `citri-control install`.
          # Read by examples/*.sh (bash source) and by citri-server (Ruby).
          # No secrets here: CITRI_CONTROL_TOKEN_FILE is the path of the token, never the token.
        HEADER
        Config::KEYS.each { |key| conf_text << "#{key}='#{conf_values.fetch(key)}'\n" }
        FileUtils.mkdir_p(File.dirname(conf_path))
        File.write(conf_path, conf_text)
        File.chmod(0o644, conf_path)
        best_effort_chown(conf_path, user)

        reload_units(runner)
        puts "citri-control installed. Next:"
        puts "  sudo systemctl enable --now citri-control.service"
        puts "  sudo systemctl enable citri-server.service citri-qwen4.service"
        puts "  then start/stop engines from the dashboard Controls tab"
        true
      end

      def self.remove(root: '/', runner: nil)
        (UNIT_FILES + ['citri-control.sudoers']).each do |name|
          best_effort(runner, 'disable', '--now', unit_name_for(name))
        end
        removed = 0
        UNIT_FILES.each do |name|
          path = File.join(root, 'etc', 'systemd', 'system', name)
          if File.file?(path)
            File.unlink(path)
            removed += 1
          end
        end
        sudoers_path = File.join(root, 'etc', 'sudoers.d', 'citri-control')
        if File.file?(sudoers_path)
          File.unlink(sudoers_path)
          removed += 1
        end
        reload_units(runner)
        puts "citri-control removed (#{removed} files). Token file kept."
        removed
      end

      # Incident 2026-12-23: `sudo citri-control install` created the token owned
      # by root, so the %user%-running dashboard got EACCES. When running as root,
      # hand the token and its directory to the target user. Best-effort: skip if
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
        warn("citri-control: could not chown #{path} to #{user} - continuing")
      end

      def self.unit_name_for(file)
        file.sub('.sudoers', '.service')
      end

      def self.best_effort(runner, *args)
        runner&.apply(*args)
      rescue StandardError
        nil
      end

      def self.reload_units(runner)
        runner ||= SystemctlRunner.new
        best_effort(runner, 'daemon-reload')
      end

      def self.default_sudoers_validator(text)
        tmp = Tempfile.new(['citri-sudoers', '.tmp'])
        begin
          tmp.write(text)
          tmp.close
          _out, _err, status = Open3.capture3('/usr/sbin/visudo', '-cf', tmp.path)
          status.success?
        rescue Errno::ENOENT
          # visudo not installed (e.g. Docker test image): fail loudly instead of
          # writing an unvalidated sudoers file.
          raise Error, 'visudo not available - install sudo or run install on the target host'
        ensure
          tmp.unlink if tmp && File.exist?(tmp.path.to_s)
        end
      end
    end
  end
end
