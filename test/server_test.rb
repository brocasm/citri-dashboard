# frozen_string_literal: true

require_relative 'test_helper'
require 'socket'

# Wave 3: control daemon protocol + installer templates.
# Real unix sockets (Socket.unix_server_socket) in a tmpdir; fake runner so
# tests never touch systemd or sudo.
module ControlTestHelpers
  TOKEN = 'a' * 64

  # Fake runner: records every call; states/calls are injected per test.
  class FakeRunner
    attr_reader :calls
    attr_accessor :states, :apply_result, :apply_results, :reset_calls, :term_pids

    def initialize(states: {})
      @states = states
      @calls = []
      @reset_calls = []
      @term_pids = []
      @apply_result = ['ok', '', status_ok]
      @apply_results = {}
    end

    def status_ok
      @status_ok ||= Struct.new(:exitstatus, :success?).new(0, true)
    end

    def status_fail(code = 1)
      Struct.new(:exitstatus, :success?).new(code, false)
    end

    def is_active(unit)
      @calls << ['is-active', unit]
      @states.fetch(unit, 'inactive')
    end

    def apply(action, unit)
      @calls << ['apply', action, unit]
      if @apply_results.key?([action, unit])
        return @apply_results[[action, unit]]
      end

      @apply_result
    end

    def reset_failed(unit)
      @calls << ['reset-failed', unit]
      @reset_calls << unit
      @apply_result
    end

    # Daemon guard hook: same result as apply/reset_failed.
    def call_guarded(method, *args, pid_box: nil)
      case method
      when :apply then apply(*args)
      when :reset_failed then reset_failed(*args)
      else public_send(method, *args)
      end
    end
  end

  # Fake runner whose apply blocks past the daemon guard (timeout case).
  # The gate is released by the test after the guard has fired.
  class SlowRunner < FakeRunner
    def initialize(states: {}, gate:)
      super(states: states)
      @gate = gate
    end

    def apply(action, unit)
      @calls << ['apply', action, unit]
      @gate.pop
      @apply_result
    end

    def call_guarded(method, *args, pid_box: nil)
      apply(*args)
    end
  end
  # P5 hotfix 8: runner whose apply blocks for `seconds` (simulated slow boot).
  class SleepingRunner < FakeRunner
    def initialize(seconds:)
      super()
      @seconds = seconds
    end

    def apply(action, unit)
      sleep(@seconds)
      super
    end
  end
end

class ServerDaemonTest < Minitest::Test
  include ControlTestHelpers

  def setup
    @dir = Dir.mktmpdir('citri-server-test')
    @socket_path = File.join(@dir, 'control.sock')
    @token_path = File.join(@dir, 'token')
    @audit_path = File.join(@dir, 'audit.jsonl')
    File.write(@token_path, TOKEN)
    File.chmod(0o600, @token_path)
    @logger = StringIO.new
    @runner = FakeRunner.new
    @runner.instance_variable_set(:@status_ok,
                                  Struct.new(:exitstatus, :success?).new(0, true))
    @daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: @socket_path, token_path: @token_path,
      audit_path: @audit_path, runner: @runner, logger: @logger
    )
    @server_thread = @daemon.serve_thread
  end

  def teardown
    @daemon.stop
    @server_thread&.kill
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  # Explicit hash: Ruby 3 would parse `request('k' => v)` as keyword args.
  # `raw:` writes the line verbatim; pass the trailing newline yourself.
  def request(payload, raw: nil)
    UNIXSocket.open(@socket_path) do |sock|
      sock.write(raw || "#{JSON.generate(payload)}\n")
      JSON.parse(sock.gets)
    end
  end

  def audit_lines
    File.readlines(@audit_path).map { |l| JSON.parse(l) }
  end

  def last_audit
    audit_lines.last
  end

  # --- W3-T1 protocol cases ---

  def test_status_returns_both_backends_and_busy_false
    @runner.states = { 'citri-qwen4.service' => 'active', 'citri-muse.service' => 'inactive' }
    reply = request({'action' => 'status', 'token' => TOKEN})

    assert_equal true, reply['ok']
    assert_equal false, reply['busy']
    assert_equal 2, reply['backends'].size
    qwen4 = reply['backends'].find { |b| b['backend'] == 'qwen4' }
    muse = reply['backends'].find { |b| b['backend'] == 'muse' }
    assert_equal 'citri-qwen4.service', qwen4['unit']
    assert_equal 'active', qwen4['state']
    assert_equal true, qwen4['active']
    assert_equal 'inactive', muse['state']
    assert_equal false, muse['active']
    assert_equal [], reply['recent']
  end

  def test_start_without_confirm_succeeds_with_exact_runner_args
    reply = request({'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN})

    assert_equal true, reply['ok']
    assert_equal 'start', reply['action']
    assert_equal 'citri-qwen4.service', reply['unit']
    assert_equal 0, reply['exit_status']
    assert_includes @runner.calls, ['apply', 'start', 'citri-qwen4.service']
    # never any shell string: the runner received argv pieces only
    assert_equal ['apply', 'start', 'citri-qwen4.service'],
                 @runner.calls.find { |c| c[0] == 'apply' }
  end

  def test_wrong_token_is_rejected_and_audited_without_runner_call
    before = @runner.calls.size
    reply = request({'action' => 'start', 'backend' => 'qwen4', 'token' => 'wrong'})

    assert_equal false, reply['ok']
    assert_equal 'bad_token', reply['code']
    assert_equal before, @runner.calls.size, 'runner must not be called on bad token'
    assert_equal false, last_audit['token_ok']
    assert_equal 'bad_token', last_audit['code']
  end

  def test_unknown_action_is_rejected_and_socket_stays_usable
    reply = request({'action' => 'explode', 'backend' => 'qwen4', 'token' => TOKEN})
    assert_equal 'invalid_action', reply['code']
    assert_equal 'explode', reply['action'] # echoed truncated, never executed

    # socket still usable afterwards
    ok = request({'action' => 'status', 'token' => TOKEN})
    assert_equal true, ok['ok']
  end

  def test_unknown_backend_is_rejected
    reply = request({'action' => 'start', 'backend' => 'sshd', 'token' => TOKEN})
    assert_equal false, reply['ok']
    assert_equal 'invalid_backend', reply['code']
  end

  def test_missing_keys_are_invalid_request
    reply = request({'action' => 'start', 'token' => TOKEN})
    assert_equal false, reply['ok']
    assert_equal 'invalid_backend', reply['code'] # backend missing

    reply2 = request({'action' => 'start', 'backend' => 'qwen4'})
    assert_equal 'bad_token', reply2['code'] # token missing
  end

  def test_oversized_line_is_invalid_request_and_socket_stays_usable
    big = JSON.generate('action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN,
                        'pad' => 'x' * 5000)
    reply = request(nil, raw: big + "\n")
    assert_equal false, reply['ok']
    assert_equal 'invalid_request', reply['code']

    ok = request({'action' => 'status', 'token' => TOKEN})
    assert_equal true, ok['ok']
  end

  def test_malformed_json_is_invalid_request
    reply = request(nil, raw: "not json at all\n")
    assert_equal false, reply['ok']
    assert_equal 'invalid_request', reply['code']
  end

  def test_stop_without_confirm_is_rejected
    before = @runner.calls.size
    reply = request({'action' => 'stop', 'backend' => 'qwen4', 'token' => TOKEN})

    assert_equal false, reply['ok']
    assert_equal 'invalid_request', reply['code']
    assert_equal before, @runner.calls.size
    refute_includes @runner.calls, ['apply', 'stop', 'citri-qwen4.service']
  end

  def test_switch_stops_active_other_before_starting_target
    @runner.states = { 'citri-qwen4.service' => 'active', 'citri-muse.service' => 'inactive' }
    reply = request({'action' => 'switch', 'backend' => 'muse', 'token' => TOKEN, 'confirm' => true})

    assert_equal true, reply['ok']
    applies = @runner.calls.select { |c| c[0] == 'apply' }
    assert_equal ['apply', 'stop', 'citri-qwen4.service'], applies[0]
    assert_equal ['apply', 'start', 'citri-muse.service'], applies[1]
    assert_equal 2, applies.size
  end

  def test_switch_aborts_without_start_when_stop_fails
    @runner.states = { 'citri-qwen4.service' => 'active' }
    @runner.apply_results = { ['stop', 'citri-qwen4.service'] => ['boom', 'stop denied', @runner.status_fail(1)] }
    reply = request({'action' => 'switch', 'backend' => 'muse', 'token' => TOKEN, 'confirm' => true})

    assert_equal false, reply['ok']
    assert_equal 'stop_failed', reply['code']
    applies = @runner.calls.select { |c| c[0] == 'apply' }
    assert_equal [['apply', 'stop', 'citri-qwen4.service']], applies
  end

  def test_start_on_failed_unit_resets_first
    @runner.states = { 'citri-qwen4.service' => 'failed' }
    reply = request({'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN})

    assert_equal true, reply['ok']
    kinds = @runner.calls.map { |c| c[0] }
    assert_equal ['is-active', 'reset-failed', 'apply'], kinds.first(3)
    assert_equal 'citri-qwen4.service', @runner.calls[1][1]
  end

  def test_action_timeout_reports_timeout_code
    gate = Queue.new
    runner = SlowRunner.new(states: {}, gate: gate)
    socket2 = File.join(@dir, 'control2.sock')
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket2, token_path: @token_path,
      audit_path: @audit_path, runner: runner, logger: @logger, guard: 0.2
    )
    thread = daemon.serve_thread
    begin
      reply = nil
      client = Thread.new do
        UNIXSocket.open(socket2) do |sock|
          sock.write(JSON.generate({ 'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN }))
          sock.write("\n")
          reply = JSON.parse(sock.gets)
        end
      end
      # release the runner only after the guard fired
      sleep 0.5
      gate.push(:done)
      client.join(5)
      assert_equal 'timeout', reply['code']
      assert_equal 'timeout', last_audit['code']
    ensure
      daemon.stop
      thread&.kill
      client&.kill
    end
  end

  # P5 hotfix 8 (prod, screenshot PO): a slow engine boot (~35 s simulated)
  # must answer ok instead of failing at the old wall-clock limits.
  def test_slow_start_past_30s_answers_ok
    socket2 = File.join(@dir, 'slow-start.sock')
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket2, token_path: @token_path,
      audit_path: @audit_path, runner: SleepingRunner.new(seconds: 35),
      logger: @logger
    )
    thread = daemon.serve_thread
    begin
      reply = nil
      Thread.new do
        UNIXSocket.open(socket2) do |sock|
          sock.write(JSON.generate({ 'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN }))
          sock.write("\n")
          reply = JSON.parse(sock.gets)
        end
      end.join(60)
      assert_equal true, reply['ok']
      assert_nil reply['code']
    ensure
      daemon.stop
      thread&.kill
    end
  end

  # P5 hotfix 8: a supervisor code (engine_exited) must reach the bridge
  # caller unchanged — no generic code masks it.
  def test_engine_exited_code_reaches_bridge_caller_unchanged
    socket2 = File.join(@dir, 'engine-exited.sock')
    runner = FakeRunner.new
    runner.apply_results = { ['start', 'citri-qwen4.service'] => ['code=engine_exited', '', runner.status_fail(1)] }
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket2, token_path: @token_path,
      audit_path: @audit_path, runner: runner, logger: @logger
    )
    thread = daemon.serve_thread
    begin
      bridge = Citri::Dashboard::Server::Bridge.new(
        socket_path: socket2, token_path: @token_path, logger: @logger
      )
      reply = bridge.call('start', 'qwen4')
      assert_equal false, reply['ok']
      assert_equal 'engine_exited', reply['code']
    ensure
      daemon.stop
      thread&.kill
    end
  end

  # P5 hotfix 8: a real bridge read timeout must report `timeout`, not the
  # generic `unknown_error` that masked the cause in prod. Default is 300 s;
  # injected here so the test stays fast — same code path.
  def test_bridge_read_timeout_reports_timeout_code
    socket2 = File.join(@dir, 'bridge-timeout.sock')
    bridge = Citri::Dashboard::Server::Bridge.new(
      socket_path: socket2, token_path: @token_path,
      logger: @logger, action_timeout: 0.2
    )
    server = UNIXServer.new(socket2)
    held = Queue.new
    server_thread = Thread.new do
      conn = server.accept
      held.push(conn)
      sleep 30 # hold the connection open: the daemon never replies
    end
    begin
      reply = bridge.call('start', 'qwen4')
      assert_equal false, reply['ok']
      assert_equal 'timeout', reply['code']
    ensure
      server_thread&.kill
      server.close
      conn = (held.pop(true) rescue nil)
      conn&.close
    end
  end

  def test_every_case_appends_one_parseable_audit_line
    request({'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN})
    entry = last_audit
    assert_equal ControlTestHelpers::TOKEN, TOKEN
    assert_equal %w[ts action backend unit result code exit_status duration_ms error token_ok],
                 entry.keys
    assert_equal 'ok', entry['result']
    assert_nil entry['code']
    assert_equal true, entry['token_ok']
    assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/, entry['ts'])
    # token never appears in the audit line or its mirror
    refute_includes @logger.string, TOKEN
  end

  def test_token_file_mode_0644_refuses_to_run
    File.write(@token_path, TOKEN)
    File.chmod(0o644, @token_path)
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: File.join(@dir, 'never.sock'), token_path: @token_path,
      audit_path: @audit_path, runner: @runner, logger: @logger
    )
    err = assert_raises(Citri::Dashboard::Server::Error) { daemon.run }
    assert_match(/owner-only/, err.message)
  end

  def test_socket_file_mode_is_0600
    assert_equal 0o600, File.stat(@socket_path).mode & 0o7777
  end

  def test_status_reports_busy_true_while_mutating_action_holds_mutex
    gate = Queue.new
    runner = SlowRunner.new(states: {}, gate: gate)
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: @socket_path, token_path: @token_path,
      audit_path: @audit_path, runner: runner, logger: @logger
    )
    # reuse the already-bound @socket_path: stop the setup daemon first
    @daemon.stop
    @server_thread&.kill
    thread = daemon.serve_thread
    begin
      # fire a mutating action that blocks in the runner (holds the mutex)
      action_thread = Thread.new do
        UNIXSocket.open(@socket_path) do |sock|
          sock.write(JSON.generate({ 'action' => 'stop', 'backend' => 'qwen4',
                                     'token' => TOKEN, 'confirm' => true }))
          sock.write("\n")
          sock.gets
        end
      end
      sleep 0.2 # let the action reach the runner
      busy = request({ 'action' => 'status', 'token' => TOKEN })
      assert_equal true, busy['busy'], 'status must answer busy:true without blocking'
      gate.push(:done)
      action_thread.join(5)
    ensure
      daemon.stop
      thread&.kill
      action_thread&.kill
    end
  end

  def test_status_recent_includes_last_ten_audit_entries
    12.times do |i|
      request({'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN})
    end
    reply = request({'action' => 'status', 'token' => TOKEN})
    assert_equal 10, reply['recent'].size
    assert_equal 'start', reply['recent'].last['action']
  end

  # Phase 5 W3-T2: supervisor codes (engine_exited / port_exhausted / ...)
  # surface through the daemon unchanged — the SupervisorRunner adapter
  # carries the code on the failed status.
  def test_supervisor_runner_failures_yield_the_supervisor_code
    sup = Object.new
    sup.define_singleton_method(:start) { |_b| { ok: false, code: 'engine_exited' } }
    sup.define_singleton_method(:stop) { |_b| { ok: true, code: nil } }
    sup.define_singleton_method(:restart) { |_b| { ok: true, code: nil } }
    sup.define_singleton_method(:switch) { |_b| { ok: true, code: nil } }
    sup.define_singleton_method(:status) { |_b| { state: 'ready', port: 9911, models: [] } }
    runner = Citri::Dashboard::Server::SupervisorRunner.new(sup)
    socket = File.join(@dir, 'sup.sock')
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket, token_path: @token_path,
      audit_path: @audit_path, runner: runner, logger: @logger
    )
    thread = daemon.serve_thread
    begin
      reply = nil
      UNIXSocket.open(socket) do |sock|
        sock.write("#{JSON.generate({ 'action' => 'start', 'backend' => 'qwen4', 'token' => TOKEN })}\n")
        reply = JSON.parse(sock.gets)
      end
      assert_equal false, reply['ok']
      assert_equal 'engine_exited', reply['code']
    ensure
      daemon.stop
      thread&.kill
    end
  end

  # --- Phase 4 W1-T3: serve paths come from the conf, not the environment ---

  def test_serve_paths_ignores_env_and_reads_the_conf
    conf = File.join(@dir, 'server.conf')
    File.write(conf, <<~CONF)
      CITRI_USER='deploy'
      CITRI_DIR='/srv/citri'
      CITRI_ALLOWED_HOST='example.net'
      CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
      CITRI_SERVER_SOCKET='#{File.join(@dir, 'conf.sock')}'
      CITRI_SERVER_TOKEN_FILE='#{File.join(@dir, 'conf-token')}'
      CITRI_SERVER_AUDIT_LOG='#{File.join(@dir, 'conf-audit.jsonl')}'
    CONF
    ENV['CITRI_SERVER_SOCKET'] = '/bogus/env.sock'

    paths = Citri::Dashboard::Server.serve_paths(conf)
    assert_equal File.join(@dir, 'conf.sock'), paths[:socket_path]
    assert_equal File.join(@dir, 'conf-token'), paths[:token_path]
    assert_equal File.join(@dir, 'conf-audit.jsonl'), paths[:audit_path]
    refute_includes paths.values, '/bogus/env.sock'
  ensure
    ENV.delete('CITRI_SERVER_SOCKET')
  end

  def test_cli_serve_with_missing_conf_exits_1_with_install_remedy
    stderr = StringIO.new
    code = Citri::Dashboard::Server.cli(
      ['serve', '--conf', '/nonexistent/server.conf'], stdout: StringIO.new, stderr: stderr
    )
    assert_equal 1, code
    assert_match(/citri-server install/, stderr.string)
  end

  # --- info-update-release Task C: the manual update action ---

  # Fake updater: records calls, returns a canned result (or raises).
  class FakeUpdater
    attr_reader :calls

    def initialize(result: { ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, raise_error: nil)
      @result = result
      @raise_error = raise_error
      @calls = 0
    end

    def update
      @calls += 1
      raise @raise_error if @raise_error
      @result
    end
  end

  def update_daemon(updater:, restarts: nil, guard: Citri::Dashboard::Server::UPDATE_TIMEOUT)
    socket = File.join(@dir, 'update.sock')
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket, token_path: @token_path, audit_path: @audit_path,
      runner: @runner, logger: @logger, guard: guard,
      updater: updater,
      on_restart: restarts ? -> { restarts << 1 } : nil
    )
    thread = daemon.serve_thread
    [daemon, thread, socket]
  end

  def request_on(socket, payload)
    reply = nil
    UNIXSocket.open(socket) do |sock|
      sock.write("#{JSON.generate(payload)}\n")
      reply = JSON.parse(sock.gets)
    end
    reply
  end

  def test_update_success_replies_installed_list_and_restarts_once
    updater = FakeUpdater.new
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN, 'confirm' => true })
      assert_equal true, reply['ok']
      assert_equal 'update', reply['action']
      assert_equal true, reply['restart']
      assert_equal [{ 'gem' => 'citri-server', 'version' => '0.2.1' }], reply['installed']
      assert_equal 1, updater.calls
      sleep 0.1
      assert_equal [1], restarts, 'on_restart invoked exactly once after the reply'
      entry = last_audit
      assert_equal 'update', entry['action']
      assert_equal 'ok', entry['result']
      assert_nil entry['code']
      refute_includes JSON.generate(entry), TOKEN
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_update_without_confirm_is_rejected_and_updater_not_called
    updater = FakeUpdater.new
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN })
      assert_equal false, reply['ok']
      assert_equal 'invalid_request', reply['code']
      assert_equal 0, updater.calls
      assert_empty restarts
      assert_equal 'invalid_request', last_audit['code']
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_update_ignores_any_backend_field
    updater = FakeUpdater.new
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      %w[qwen4 bogus].each do |backend|
        reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN,
                                     'confirm' => true, 'backend' => backend })
        assert_equal true, reply['ok'], backend
        assert_equal 'update', reply['action']
      end
      assert_equal 2, updater.calls
      assert_equal [1, 1], restarts
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_update_failure_reports_update_failed_without_restart
    updater = FakeUpdater.new(result: { ok: false, installed: [],
                                        failed: { gem: 'citri', code: 'checksum_mismatch' } })
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN, 'confirm' => true })
      assert_equal false, reply['ok']
      assert_equal 'update_failed', reply['code']
      assert_equal 'update failed: citri (checksum_mismatch)', reply['error']
      assert_empty restarts, 'no restart on failure'
      entry = last_audit
      assert_equal 'update_failed', entry['code']
      assert_equal 'error', entry['result']
      assert_includes entry['error'], 'citri: checksum_mismatch'
      refute_includes JSON.generate(entry), TOKEN
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_update_updater_raising_reports_update_failed_without_restart
    updater = FakeUpdater.new(raise_error: RuntimeError.new('boom'))
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN, 'confirm' => true })
      assert_equal false, reply['ok']
      assert_equal 'update_failed', reply['code']
      assert_equal 'boom', reply['error']
      assert_empty restarts
      assert_equal 'update_failed', last_audit['code']
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_update_while_another_action_holds_the_lock_is_busy
    gate = Queue.new
    runner = SlowRunner.new(states: {}, gate: gate)
    socket = File.join(@dir, 'busy.sock')
    updater = FakeUpdater.new
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket, token_path: @token_path, audit_path: @audit_path,
      runner: runner, logger: @logger, updater: updater
    )
    thread = daemon.serve_thread
    begin
      action_thread = Thread.new do
        UNIXSocket.open(socket) do |sock|
          sock.write(JSON.generate({ 'action' => 'stop', 'backend' => 'qwen4',
                                     'token' => TOKEN, 'confirm' => true }))
          sock.write("\n")
          sock.gets
        end
      end
      sleep 0.2 # the mutating action holds the mutex inside the runner
      reply = request_on(socket, { 'action' => 'update', 'token' => TOKEN, 'confirm' => true })
      assert_equal false, reply['ok']
      assert_equal 'busy', reply['code']
      assert_equal 0, updater.calls
      gate.push(:done)
      action_thread.join(5)
    ensure
      daemon.stop
      thread&.kill
      action_thread&.kill
    end
  end

  def test_update_with_bad_token_is_rejected
    updater = FakeUpdater.new
    restarts = []
    daemon, thread, socket = update_daemon(updater: updater, restarts: restarts)
    begin
      reply = request_on(socket, { 'action' => 'update', 'token' => 'wrong', 'confirm' => true })
      assert_equal false, reply['ok']
      assert_equal 'bad_token', reply['code']
      assert_equal 0, updater.calls
      assert_empty restarts
    ensure
      daemon.stop
      thread&.kill
    end
  end

  def test_invalid_action_still_invalid_action
    updater = FakeUpdater.new
    daemon, thread, socket = update_daemon(updater: updater)
    begin
      reply = request_on(socket, { 'action' => 'explode', 'token' => TOKEN, 'confirm' => true })
      assert_equal false, reply['ok']
      assert_equal 'invalid_action', reply['code']
      assert_equal 0, updater.calls
    ensure
      daemon.stop
      thread&.kill
    end
  end
end

# Phase 5 W2-T4: `citri-server serve` runs the monolith — the unified router
# (Citri::Router::Server) plus the control daemon whose runner is the
# SupervisorRunner adapter. Everything is injected: no systemd, no sudo, no
# real engine child.
class ServerServeMonolithTest < Minitest::Test
  include ControlTestHelpers

  # Supervisor stand-in: backend => entry, the daemon vocabulary is what the
  # adapter must translate (state: active|activating|inactive|failed).
  class FakeSupervisor
    attr_reader :calls

    def initialize(states = {})
      @states = states
      @calls = []
    end

    def status(backend)
      state = @states.fetch(backend) { 'inactive' }
      { state: state, port: state == 'ready' ? 9911 : nil, models: [] }
    end

    def start(backend)
      @calls << ['start', backend]
      { ok: true, code: nil }
    end

    def stop(backend)
      @calls << ['stop', backend]
      { ok: true, code: nil }
    end

    def restart(backend)
      @calls << ['restart', backend]
      { ok: true, code: nil }
    end

    def switch(backend)
      @calls << ['switch', backend]
      { ok: true, code: nil }
    end

    # Autoup contract (W3-T3): starts known backends in order; unknown names
    # warn and are skipped, never recorded as a call. `names` is a list.
    def autoup!(names, logger: $stderr)
      names.each do |name|
        unless %w[qwen4 muse].include?(name)
          logger.puts("citri-server: autoup: unknown backend #{name.inspect} - skipped")
          next
        end

        @calls << ['start', name]
      end
    end

    # Router contract (hotfix 7): mounted -> [name, entry] for the ready
    # engine, or nil. Only the RAW supervisor answers this — the runner does
    # not proxy it.
    def mounted
      name, state = @states.find { |_name, state| state == 'ready' }
      return nil unless name

      [name, { state: state, port: 9911, models: [] }]
    end
  end

  def setup
    @dir = Dir.mktmpdir('citri-serve-test')
    @conf = File.join(@dir, 'server.conf')
    File.write(@conf, <<~CONF)
      CITRI_USER='deploy'
      CITRI_DIR='#{@dir}'
    CITRI_ALLOWED_HOST='127.0.0.1'
      CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
      CITRI_SERVER_SOCKET='#{@dir}/monolith.sock'
      CITRI_SERVER_TOKEN_FILE='#{@dir}/token'
      CITRI_SERVER_AUDIT_LOG='#{@dir}/audit.jsonl'
      CITRI_API_KEY='tok-aaaa-1234'
    CONF
    File.write(File.join(@dir, 'token'), TOKEN)
    File.chmod(0o600, File.join(@dir, 'token'))
    @supervisor = FakeSupervisor.new
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  def serve(opts = {})
    out = StringIO.new
    err = StringIO.new
    code = Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf, '--port', '0'], stdout: out, stderr: err, **opts
    )
    [code, out, err]
  end

  def wait_until
    50.times do
      return true if yield
      sleep 0.02
    end
    false
  end

  # USAGE must mention --port (the new serve flag).
  def test_usage_mentions_port
    out = StringIO.new
    code = Citri::Dashboard::Server.cli(['--help'], stdout: out, stderr: StringIO.new)
    assert_equal 0, code
    assert_match(/--port/, out.string)
  end

  # serve builds the router (fake supervisor injected) and the daemon in a
  # thread: /control/status answers from the supervisor, not the dashboard app.
  def test_serve_runs_router_with_supervisor_control_and_daemon_thread
    code, out, _err = serve(supervisor: @supervisor, handler: nil)
    assert_equal 0, code, 'serve must exit cleanly after starting'
    port = out.string[/127\.0\.0\.1:(\d+)/, 1]&.to_i
    refute_nil port, "no bound port printed: #{out.string.inspect}"

    # HTTP surface: /control/status answers from the injected supervisor.
    uri = URI.parse("http://127.0.0.1:#{port}/control/status")
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.get(uri.request_uri,
      'Authorization' => "Bearer tok-aaaa-1234") }
    assert_equal '200', res.code
    payload = JSON.parse(res.body)
    assert_equal true, payload['ok']
    states = payload['backends'].to_h { |b| [b['backend'], b['state']] }
    assert_equal({ 'qwen4' => 'inactive', 'muse' => 'inactive' }, states)

    # /control/action reaches the supervisor through the daemon.
    uri = URI.parse("http://127.0.0.1:#{port}/control/action")
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.post(uri.request_uri,
      JSON.generate({ 'action' => 'start', 'backend' => 'muse' }),
      'Content-Type' => 'application/json', 'Authorization' => 'Bearer tok-aaaa-1234') }
    assert_equal '200', res.code
    assert_equal true, JSON.parse(res.body)['ok']
    assert_includes @supervisor.calls, ['start', 'muse']
  end

  # W3-T3: CITRI_AUTOUP_BACKENDS starts the listed engines after the HTTP
  # listener is up, in list order. The fake supervisor records the calls.
  def test_serve_autoup_starts_listed_backends_in_order
    File.write(@conf, "CITRI_AUTOUP_BACKENDS='qwen4,muse'\n", mode: 'a')
    serve(supervisor: @supervisor)
    wait_until { @supervisor.calls.include?(['start', 'muse']) }
    assert_equal [['start', 'qwen4'], ['start', 'muse']], @supervisor.calls
  end

  # P5 hotfix2 (production crash): in prod the supervisor is a
  # SupervisorRunner adapter (control.rb serve wraps production_supervisor),
  # which does not respond to autoup! and must be unwrapped to the inner
  # supervisor. Regression test: no NameError, inner supervisor gets autoup!.
  def test_serve_autoup_unwraps_supervisor_runner_adapter
    fake = FakeSupervisor.new
    File.write(@conf, "CITRI_AUTOUP_BACKENDS='qwen4'\n", mode: 'a')
    runner = Citri::Dashboard::Server::SupervisorRunner.new(fake)
    code, = serve(supervisor: runner)
    assert_equal 0, code
    wait_until { fake.calls.include?(['start', 'qwen4']) }
    assert_equal [['start', 'qwen4']], fake.calls
  end

  # P5 hotfix 7 (gpu-box prod crash): serve wraps the production supervisor
  # in a SupervisorRunner for the daemon, but build_router received the WRAPPER.
  # Every /v1/chat/completions then died with NoMethodError: undefined method
  # 'mounted' for an instance of SupervisorRunner (HTTP 500). The router must
  # get the RAW supervisor: a ready fake engine must route the request
  # (503 engine unavailable — nothing listens on 9911 in the test container).
  def test_serve_v1_chat_completions_reaches_raw_supervisor_mounted
    fake = FakeSupervisor.new('qwen4' => 'ready')
    runner = Citri::Dashboard::Server::SupervisorRunner.new(fake)
    code, out, err = serve(supervisor: runner)
    assert_equal 0, code, "serve must boot: #{err.string}"
    port = out.string[/127\.0\.0\.1:(\d+)/, 1]&.to_i
    refute_nil port, "no bound port printed: #{out.string.inspect}"

    uri = URI.parse("http://127.0.0.1:#{port}/v1/chat/completions")
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.post(uri.request_uri,
      JSON.generate({ 'model' => 'qwen4', 'messages' => [] }),
      'Content-Type' => 'application/json', 'Authorization' => 'Bearer tok-aaaa-1234') }
    assert_equal '503', res.code,
                 "expected routed 503 engine unavailable, got #{res.code} #{res.body}"
    assert_equal 'engine unavailable', JSON.parse(res.body)['error']
  end

  # An unknown name warns and is skipped; a known one still starts. Never a
  # boot failure (serve still exited 0).
  def test_serve_autoup_unknown_backend_warns_and_skips
    File.write(@conf, "CITRI_AUTOUP_BACKENDS='bogus,qwen4'\n", mode: 'a')
    err = StringIO.new
    code = Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf, '--port', '0'],
      stdout: StringIO.new, stderr: err, supervisor: @supervisor
    )
    assert_equal 0, code
    wait_until { @supervisor.calls.include?(['start', 'qwen4']) }
    assert_equal [['start', 'qwen4']], @supervisor.calls
    assert_match(/bogus/, err.string)
  end

  # Empty or absent CITRI_AUTOUP_BACKENDS: nothing is started.
  def test_serve_autoup_empty_or_absent_starts_nothing
    serve(supervisor: @supervisor)
    sleep 0.2
    assert_empty @supervisor.calls

    File.write(@conf, "CITRI_AUTOUP_BACKENDS=''\n", mode: 'a')
    serve(supervisor: FakeSupervisor.new)
    sleep 0.2
    assert_empty @supervisor.calls
  end

  # The daemon keeps its unix socket; a direct daemon request still works.
  def test_serve_daemon_socket_stays_usable
    serve(supervisor: @supervisor)
    socket = File.join(@dir, 'monolith.sock')
    reply = nil
    50.times do
      break if File.socket?(socket)
      sleep 0.02
    end
    assert File.socket?(socket), 'unix socket never appeared'
    UNIXSocket.open(socket) do |sock|
      sock.write("#{JSON.generate({ 'action' => 'status', 'token' => TOKEN })}\n")
      reply = JSON.parse(sock.gets)
    end
    assert_equal true, reply['ok']
  end

  # P5 hotfix regression: serve WITHOUT an injected supervisor or factory
  # (the production fallback path) must boot. The old stub crashed with
  # NameError (unqualified `Catalog`) before ever serving a request.
  def test_serve_without_supervisor_boots_with_production_wiring
    code, out, err = serve
    assert_equal 0, code, "serve must boot without an injected supervisor: #{err.string}"
    assert_match(%r{listening on http://127\.0\.0\.1:\d+}, out.string)
  end

  # P5 hotfix: the production wiring really spawns, kills and reaps an OS
  # child, and writes per-backend engine logs. The contract is the one the
  # supervisor tests fake: @spawn.call(argv, io) -> pid, @kill.call(pid, sig),
  # @reap.call(pid) -> true once reaped (non-blocking probe).
  def test_production_supervisor_wiring_spawns_kills_and_reaps_a_real_child
    sup = Citri::Dashboard::Server.production_supervisor('CITRI_DIR' => @dir)
    spawn = sup.instance_variable_get(:@spawn)
    kill = sup.instance_variable_get(:@kill)
    reap = sup.instance_variable_get(:@reap)

    pid = spawn.call(['sleep', '30'], File.open(File.join(@dir, 'child.out'), 'w'))
    assert_kind_of Integer, pid
    assert_equal false, reap.call(pid), 'a live child must not report reaped'

    kill.call(pid, 'TERM')
    50.times do
      break if reap.call(pid) == true
      sleep 0.02
    end
    assert_equal true, reap.call(pid), 'a TERM-ed child must be reaped'
    assert_equal true, reap.call(pid), 'reaping a gone child must stay true (ECHILD)'
    kill.call(pid, 'TERM') # ESRCH on a dead pid must be swallowed

    log_io = sup.instance_variable_get(:@log_io)
    io = log_io.call('qwen4')
    io.write("engine log line\n")
    io.close
    assert_equal "engine log line\n", File.read(File.join(@dir, 'logs', 'engine-qwen4.log'))
  end

  # P5 hotfix 5 regression: the rackup binstub belongs to the `rackup` gem,
  # not `rack`. Gem.bin_path('rack', 'rackup') raises GemNotFoundException,
  # the old rescue fell back to a bare 'rackup' (relative, not on systemd's
  # PATH) and the engine spawn died with Errno::ENOENT before writing any log.
  # resolve_rackup must return an ABSOLUTE, EXISTING path.
  def test_resolve_rackup_returns_absolute_existing_path
    path = Citri::Dashboard::Server.resolve_rackup
    assert File.absolute_path?(path), "rackup must resolve to an absolute path, got: #{path}"
    assert File.exist?(path), "rackup path must exist: #{path}"
  end

  # P5 hotfix 9 integration: serve with an external CITRI_ALLOWED_HOST really
  # binds WEBrick on 0.0.0.0 (ephemeral --port 0 path), and the wildcard bind
  # still answers on loopback so local control keeps working.
  def test_serve_binds_wildcard_when_allowed_host_is_external
    File.write(@conf, File.read(@conf)
                      .sub("CITRI_ALLOWED_HOST='127.0.0.1'", "CITRI_ALLOWED_HOST='203.0.113.10'"))
    captured = nil
    server_class = Rackup::Handler::WEBrick::Server
    original = server_class.method(:new)
    server_class.define_singleton_method(:new) do |app, opts = {}, *rest|
      captured = opts
      original.call(app, opts, *rest)
    end
    begin
      code, out, _err = serve(supervisor: @supervisor, handler: nil)
    ensure
      server_class.define_singleton_method(:new, original)
    end
    assert_equal 0, code, out.string
    assert_equal '0.0.0.0', captured[:BindAddress]
    port = out.string[%r{http://0\.0\.0\.0:(\d+)}, 1]&.to_i
    refute_nil port, "wildcard bind port not printed: #{out.string.inspect}"
    uri = URI.parse("http://127.0.0.1:#{port}/control/status")
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.get(uri.request_uri,
      'Authorization' => "Bearer tok-aaaa-1234") }
    assert_equal '200', res.code, '0.0.0.0 bind must still serve loopback clients'
  end
end

class ServerInstallerTest < Minitest::Test
  include ControlTestHelpers

  REQUIRED_KEYS = %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PUBLISHER_URL
                     CITRI_SERVER_SOCKET CITRI_SERVER_TOKEN_FILE CITRI_SERVER_AUDIT_LOG
                     CITRI_AUTOUP_BACKENDS CITRI_API_KEY CITRI_BUSY_STRICT CITRI_AUTO_SWITCH
                     CITRI_PORT CITRI_CONFIG_DIR].freeze

  def setup
    @dir = Dir.mktmpdir('citri-install-test')
    @out = StringIO.new
    @orig = $stdout
    $stdout = @out
  end

  def teardown
    $stdout = @orig
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  def install(args = {})
    defaults = {
      user: 'deploy', dir: '/home/deploy/citri-server-live',
      allowed_host: '203.0.113.10,gpu-box.example.com',
      root: @dir, token_file: File.join(@dir, 'token'),
      conf_path: File.join(@dir, 'server.conf')
    }
    Citri::Dashboard::Server.install(**defaults.merge(args))
  end

  def unit_path(name, service: 'systemd')
    case service
    when 'systemd' then File.join(@dir, 'etc', 'systemd', 'system', name)
    when 'openrc' then File.join(@dir, 'etc', 'init.d', name)
    end
  end

  # P5 hotfix 3 regression: the templates carry a UTF-8 em-dash; rendering
  # under a clean env (US-ASCII default_external) must not raise.
  def test_render_template_reads_utf8_template_under_ascii_default_external
    original = Encoding.default_external
    text = nil
    begin
      Encoding.default_external = Encoding::US_ASCII
      text = Citri::Dashboard::Server.render_template('citri-server.service',
                                                       user: 'x', dir: '/tmp/live',
                                                       gem_home: '/g', bin_path: '/g/bin/citri-server',
                                                       ruby_bin: '/usr/bin/ruby')
    ensure
      Encoding.default_external = original
    end
    assert_includes text, '—'
    refute_includes text, '%{'
  end

  # --- W3-T2 + P5 hotfix 10 + cfg-dir: conf with the 13 keys, in order ---

  def test_install_writes_conf_with_thirteen_keys_in_order
    conf = File.join(@dir, 'server.conf')
    install(conf_path: conf)

    assert_equal 0o644, File.stat(conf).mode & 0o7777
    values = Citri::Dashboard::Config.load(conf)
    assert_equal REQUIRED_KEYS, values.keys
    assert_equal 'deploy', values['CITRI_USER']
    assert_equal '/home/deploy/citri-server-live', values['CITRI_DIR']
    assert_equal '203.0.113.10,gpu-box.example.com', values['CITRI_ALLOWED_HOST']
    assert_equal '/run/citri-server/control.sock', values['CITRI_SERVER_SOCKET']
    assert_equal File.join(@dir, 'token'), values['CITRI_SERVER_TOKEN_FILE']
    assert_equal '/var/lib/citri-server/audit.jsonl', values['CITRI_SERVER_AUDIT_LOG']
    # optional keys: written by the installer (W3-T2), empty when not given
    assert_equal '', values['CITRI_AUTOUP_BACKENDS']
    assert_equal '', values['CITRI_BUSY_STRICT']
    assert_equal '', values['CITRI_AUTO_SWITCH']
    assert_equal '', values['CITRI_PORT']
    # cfg-dir: the generated conf names its own config dir.
    assert_equal Citri::Dashboard::Config.default_dir, values['CITRI_CONFIG_DIR']
  end

  # cfg-dir hotfix guard: the generated conf must name the RESOLVED install
  # user's config dir, not the process's Dir.home (root under sudo --user
  # deploy). 'nobody' exists in the container with home /nonexistent; explicit
  # token/conf paths isolate writes into @tmp.
  def test_generated_conf_names_resolved_user_home_config_dir
    conf = File.join(@dir, 'server.conf')
    install(user: 'nobody', token_file: File.join(@dir, 'token'), conf_path: conf)
    assert_includes File.read(conf),
                    "CITRI_CONFIG_DIR='/nonexistent/.config/citri-server'"
  end

  # cfg-dir hotfix: the installer copies examples/config_*.ru into the config
  # dir as stock templates — and NEVER overwrites an existing (prod-edited) .ru.
  def test_install_copies_example_ru_templates_without_clobbering_edits
    cfg = File.join(@dir, 'cfg')
    src = File.join(@dir, 'checkout')
    FileUtils.mkdir_p(File.join(src, 'examples'))
    FileUtils.mkdir_p(cfg)
    File.write(File.join(src, 'examples', 'config_qwen4.ru'), "MODELS = ['q']\n")
    File.write(File.join(src, 'examples', 'config_muse.ru'), "MODELS = ['m']\n")
    File.write(File.join(src, 'examples', 'config_dashboard.ru'), "run -> lambda {}\n")
    File.write(File.join(cfg, 'config_qwen4.ru'), "# edited in prod\nMODELS = ['q-edited']\n")
    original = Citri::Dashboard::Config.method(:default_dir)
    Citri::Dashboard::Config.define_singleton_method(:default_dir) { |_home = Dir.home| cfg }
    begin
      install(dir: src, conf_path: File.join(@dir, 'server.conf'))
    ensure
      Citri::Dashboard::Config.define_singleton_method(:default_dir, original)
    end
    # missing templates copied, readable
    assert_equal "MODELS = ['m']\n", File.read(File.join(cfg, 'config_muse.ru'))
    assert File.file?(File.join(cfg, 'config_dashboard.ru'))
    assert_equal 0o644, File.stat(File.join(cfg, 'config_muse.ru')).mode & 0o7777
    # the prod-edited file survives untouched
    assert_equal "# edited in prod\nMODELS = ['q-edited']\n",
                 File.read(File.join(cfg, 'config_qwen4.ru'))
  end

  # P5-D16: the api key is GENERATED when absent (32 hex chars =
  # SecureRandom.hex(16)) and printed once; it is PRESERVED when the conf
  # already carries one.
  def test_api_key_is_generated_when_absent_and_printed_once
    conf = File.join(@dir, 'server.conf')
    install(conf_path: conf)

    values = Citri::Dashboard::Config.load(conf)
    token = values['CITRI_API_KEY']
    assert_match(/\A[0-9a-f]{32}\z/, token)
    # printed exactly once in the install output (P5-D16)
    assert_equal 1, @out.string.scan(token).size
  end

  def test_api_key_is_preserved_when_conf_already_has_one
    conf = File.join(@dir, 'server.conf')
    install(conf_path: conf, api_key: 'tok-keep-me')
    values = Citri::Dashboard::Config.load(conf)
    assert_equal 'tok-keep-me', values['CITRI_API_KEY']
    refute_match(/tok-keep-me/, @out.string, 'a preserved token must not be printed')

    # second install with no --api-key keeps the existing value
    install(conf_path: conf)
    assert_equal 'tok-keep-me', Citri::Dashboard::Config.load(conf)['CITRI_API_KEY']
  end

  # gpu-box incident 2026-12-26: a legacy conf (pre-rename CITRI_CONTROL_*
  # keys) fails the new parser, and install silently generated a FRESH api
  # key — rotating the live credential out from under working clients. The
  # key must be salvaged from the unreadable conf.
  def test_api_key_is_salvaged_from_a_legacy_conf_the_new_parser_rejects
    conf = File.join(@dir, 'server.conf')
    File.write(conf, "CITRI_CONTROL_SOCKET='/run/citri-control/control.sock'\n" \
                     "CITRI_API_KEY='bonsai-legacy'\n")

    install(conf_path: conf)

    assert_equal 'bonsai-legacy', Citri::Dashboard::Config.load(conf)['CITRI_API_KEY']
    refute_match(/bonsai-legacy/, @out.string, 'a salvaged key must not be printed')
  end

  # --- W3-T2: one controller unit per service, nothing else ---

  def test_install_renders_only_the_controller_unit_and_no_sudoers
    install(service: 'systemd')

    # no engine units, no sudoers — anywhere (only the controller unit)
    assert_equal ['citri-server.service'],
                 Dir[File.join(@dir, 'etc', '**', '*')].select { |p| File.file?(p) }
                   .map { |p| File.basename(p) }.sort,
                 'engine/sudoers files must not be rendered any more'
  end

  # gpu-box incident 2026-12-26: install never created the audit parent dir,
  # so the unprivileged daemon hit ENOENT on every audit write.
  def test_install_creates_the_audit_parent_dir
    audit = File.join(@dir, 'var', 'lib', 'citri-server', 'audit.jsonl')
    install(audit_log: audit)
    assert File.directory?(File.dirname(audit)), 'install must create the audit parent dir'
  end

  # P5 hotfix 4 regression (gpu-box prod): the gem is installed user-local
  # and systemd boots with a clean env, so a bare /usr/bin/citri-server
  # ExecStart does not exist. The rendered unit must carry the real ruby +
  # binstub paths, GEM_HOME, and a RuntimeDirectory so /run/citri-server
  # exists after every boot.
  # P5 hotfix 6 (gpu-box prod): GEM_PATH must NOT be exported. An engine
  # gem (citri-qwen4-rx7900xtx) needs rake at runtime; rake lives in the
  # SYSTEM gem dir. GEM_PATH=<user only> hides it -> Gem::MissingSpecError.
  # GEM_PATH unset means rubygems defaults to GEM_HOME + system dir, which
  # is exactly what we want.
  def test_install_renders_systemd_unit_with_real_paths_gem_home_and_runtime_directory
    install(service: 'systemd')

    unit = File.read(unit_path('citri-server.service', service: 'systemd'))
    assert_includes unit, 'RuntimeDirectory=citri-server'
    assert_match(/^Environment=GEM_HOME=\S+$/, unit)
    refute_match(/^Environment=GEM_PATH=/, unit)
    assert_match(/^ExecStart=\S*ruby \S+\/bin\/citri-server serve$/, unit)
    refute_includes unit, 'ExecStart=/usr/bin/citri-server serve'
    refute_includes unit, '%{'
  end

  def test_install_renders_openrc_script_when_service_openrc
    install(service: 'openrc')

    script = File.read(unit_path('citri-server', service: 'openrc'))
    # P5 hotfix 4: same class of bug as the systemd unit — real ruby + binstub
    # paths, GEM env exported, and the /run runtime dir recreated at boot.
    assert_match(/^command="\S*ruby"$/, script)
    assert_match(%r{^command_args="\S+/bin/citri-server serve"$}, script)
    assert_match(/^export GEM_HOME="\S+"$/, script)
    # P5 hotfix 6: no GEM_PATH — unset defaults to GEM_HOME + system gems
    # (engine gem needs system rake at runtime).
    refute_match(/^export GEM_PATH=/, script)
    assert_includes script, 'checkpath'
    assert_includes script, '/run/citri-server'
    assert_includes script, 'user="deploy"'
    assert_includes script, 'directory="/home/deploy/citri-server-live"'
    refute_includes script, '%{'
    # systemd units stay absent under openrc
    refute File.exist?(unit_path('citri-server.service', service: 'systemd'))
  end

  def test_autoup_option_flows_into_the_conf
    conf = File.join(@dir, 'server.conf')
    install(conf_path: conf, autoup: 'qwen4,muse')
    assert_equal 'qwen4,muse', Citri::Dashboard::Config.load(conf)['CITRI_AUTOUP_BACKENDS']
  end

  def test_install_api_key_option_validates_and_rejects_bad_values
    err = assert_raises(Citri::Dashboard::Server::Error) do
      install(api_key: "tok\nbreak")
    end
    assert_match(/quote|newline/i, err.message)
  end

  # Incidents kept from Phase 4 (token ownership, quote rejection) ---

  def test_token_is_created_0600_with_64_hex_chars
    token = File.join(@dir, 'token')
    install(token_file: token)
    assert_equal 0o600, File.stat(token).mode & 0o7777
    assert_match(/\A[0-9a-f]{64}\z/, File.read(token))
  end

  def test_pre_existing_token_is_not_overwritten
    token = File.join(@dir, 'token')
    File.write(token, 'preexisting')
    install(token_file: token)
    assert_equal 'preexisting', File.read(token)
  end

  def test_ensure_token_owned_skips_when_user_unknown
    token = File.join(@dir, 'token')
    File.write(token, 'x')
    Citri::Dashboard::Server.ensure_token_owned(token, 'no_such_user_xyz')
    assert File.file?(token), 'install path must not fail when chown is skipped'
  end

  def test_ensure_token_owned_chowns_to_named_user_when_root
    skip unless Process.euid == 0
    token = File.join(@dir, 'token')
    File.write(token, 'x')
    Citri::Dashboard::Server.ensure_token_owned(token, 'root')
    assert_equal 0, File.stat(token).uid
  end

  def test_install_conf_chowns_to_named_user_when_root
    skip unless Process.euid == 0
    conf = File.join(@dir, 'server.conf')
    install(conf_path: conf, user: 'root')
    assert_equal 0, File.stat(conf).uid
  end

  def test_install_conf_succeeds_when_chown_user_is_unknown
    conf = File.join(@dir, 'server.conf')
    assert_equal true, install(conf_path: conf, user: 'no_such_user_xyz')
    assert File.file?(conf), 'install must not fail when conf chown is skipped'
  end

  def test_install_rejects_values_with_quote_or_newline_before_writing
    conf = File.join(@dir, 'server.conf')
    err = assert_raises(Citri::Dashboard::Server::Error) do
      install(conf_path: conf, allowed_host: "ho'st")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf), 'nothing must be written when a value is rejected'
  end

  def test_install_rejects_values_with_newline
    conf = File.join(@dir, 'server.conf')
    err = assert_raises(Citri::Dashboard::Server::Error) do
      install(conf_path: conf, audit_log: "/var/lib/citri-server\naudit.jsonl")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf)
  end

  def test_install_rejects_values_with_carriage_return
    conf = File.join(@dir, 'server.conf')
    err = assert_raises(Citri::Dashboard::Server::Error) do
      install(conf_path: conf, socket: "/run/citri-server\r.sock")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf)
  end

  # --- W3-T2: remove deletes the unit, keeps token + conf ---

  def test_remove_deletes_the_unit_and_keeps_token_and_conf
    conf = File.join(@dir, 'server.conf')
    token = File.join(@dir, 'token')
    install(conf_path: conf, token_file: token)
    removed = Citri::Dashboard::Server.remove(root: @dir)

    assert_equal 1, removed
    refute File.exist?(unit_path('citri-server.service', service: 'systemd'))
    assert File.file?(token), 'token must survive removal'
    assert File.file?(conf), 'conf must survive removal'
  end

  def test_remove_with_no_unit_reports_zero
    assert_equal 0, Citri::Dashboard::Server.remove(root: @dir)
  end

  def test_second_install_is_idempotent
    install
    install
    assert File.file?(unit_path('citri-server.service', service: 'systemd'))
    assert_equal 1, Citri::Dashboard::Server.remove(root: @dir)
  end

  # --- CLI (unchanged contract, new surface) ---

  def test_missing_allowed_host_exits_2_with_usage
    stderr = StringIO.new
    code = Citri::Dashboard::Server.cli(
      ['install', '--root', @dir, '--user', 'u'], stdout: StringIO.new, stderr: stderr
    )
    assert_equal 2, code
    assert_match(/--allowed-host/, stderr.string)
    refute_match(/CITRI_ALLOWED_HOST/, stderr.string)
  end

  # HF11 latent bug: parse_options stores flags verbatim with a dash
  # ('api-key'), while install_cmd read opts['api_key'] — the CLI flag was
  # silently ignored and install always generated a fresh key. The flag must
  # land in the generated conf.
  def test_cli_install_api_key_flag_lands_in_the_generated_conf
    conf = File.join(@dir, 'server.conf')
    code = Citri::Dashboard::Server.cli(
      ['install', '--root', @dir, '--user', 'u', '--dir', '/home/u/citri-server-live',
       '--allowed-host', 'gpu-box.example.com', '--conf', conf, '--api-key', 'tok-cli-1234'],
      stdout: @out, stderr: StringIO.new
    )
    assert_equal 0, code
    assert_equal 'tok-cli-1234', Citri::Dashboard::Config.load(conf)['CITRI_API_KEY']
    refute_match(/tok-cli-1234/, @out.string, 'an explicit api key must not be printed')
  end

  def test_cli_unknown_subcommand_exits_2
    stderr = StringIO.new
    code = Citri::Dashboard::Server.cli(['frobnicate'], stdout: StringIO.new, stderr: stderr)
    assert_equal 2, code
    assert_match(/usage:/, stderr.string)
  end

  def test_cli_help_and_version_exit_0
    out = StringIO.new
    assert_equal 0, Citri::Dashboard::Server.cli(['--help'], stdout: out, stderr: StringIO.new)
    assert_match(/usage:/, out.string)
    out = StringIO.new
    assert_equal 0, Citri::Dashboard::Server.cli(['--version'], stdout: out, stderr: StringIO.new)
    assert_match(/\A\d+\.\d+\.\d+/, out.string)
  end
end

# W3-T2: the SupervisorRunner adapter maps start/stop/restart/switch onto
# supervisor calls and carries the supervisor codes through.
class ServerSupervisorRunnerTest < Minitest::Test
  include ControlTestHelpers

  class RecordingSupervisor
    attr_reader :calls

    def initialize(reply = { ok: true, code: nil })
      @reply = reply
      @calls = []
    end

    %w[start stop restart switch].each do |name|
      define_method(name) do |backend|
        @calls << [name, backend]
        @reply
      end
    end

    def status(backend)
      { state: 'ready', port: 9911, models: [] }
    end
  end

  def test_apply_maps_onto_supervisor_calls_for_every_action
    sup = RecordingSupervisor.new
    runner = Citri::Dashboard::Server::SupervisorRunner.new(sup)

    %w[start stop restart switch].each do |action|
      _out, _err, status = runner.call_guarded(:apply, action, 'citri-qwen4.service', pid_box: [nil])
      assert status.success?, "#{action} must succeed"
    end
    assert_equal [['start', 'qwen4'], ['stop', 'qwen4'], ['restart', 'qwen4'], ['switch', 'qwen4']],
                 sup.calls
  end

  def test_failure_carries_the_supervisor_code_on_the_status
    sup = RecordingSupervisor.new(ok: false, code: 'port_exhausted')
    runner = Citri::Dashboard::Server::SupervisorRunner.new(sup)

    out, _err, status = runner.call_guarded(:apply, 'start', 'citri-qwen4.service', pid_box: [nil])
    refute status.success?
    assert_includes out, 'port_exhausted'
  end

  def test_is_active_translates_ready_to_active
    sup = RecordingSupervisor.new
    runner = Citri::Dashboard::Server::SupervisorRunner.new(sup)
    assert_equal 'active', runner.is_active('citri-qwen4.service')
  end
end

# P5 hotfix 9 (gpu-box prod crash): serve bound 127.0.0.1 in hardcode while
# CITRI_ALLOWED_HOST listed external authorities — the server was unreachable
# through the very hosts it validated. The bind address derives from conf:
# any non-loopback allowed_host entry binds 0.0.0.0; loopback-only (or
# absent/empty) keeps 127.0.0.1.
class ServerBindAddressTest < Minitest::Test
  def test_external_allowed_host_binds_all_interfaces
    assert_equal '0.0.0.0', Citri::Dashboard::Server.bind_address(
      { 'CITRI_ALLOWED_HOST' => '203.0.113.10,gpu-box.example.com' })
  end

  def test_loopback_only_allowed_host_keeps_loopback
    ['127.0.0.1', 'localhost', 'localhost.', '::1', '[::1]', '127.0.0.1:8080',
     'localhost:8080', '[::1]:8080'].each do |value|
      assert_equal '127.0.0.1',
                   Citri::Dashboard::Server.bind_address({ 'CITRI_ALLOWED_HOST' => value }),
                   "allowed_host #{value.inspect} must keep the loopback bind"
    end
  end

  def test_mixed_loopback_and_external_entries_bind_all_interfaces
    assert_equal '0.0.0.0', Citri::Dashboard::Server.bind_address(
      { 'CITRI_ALLOWED_HOST' => '127.0.0.1,203.0.113.10' })
  end

  def test_missing_or_empty_allowed_host_keeps_loopback
    assert_equal '127.0.0.1', Citri::Dashboard::Server.bind_address({})
    assert_equal '127.0.0.1', Citri::Dashboard::Server.bind_address({ 'CITRI_ALLOWED_HOST' => '' })
  end

  # Spy: bind_server must forward the derived address to WEBrick instead of
  # the old '127.0.0.1' literal.
  def test_bind_server_passes_address_to_webrick
    captured = nil
    fake = Object.new
    def fake.start; end
    handler = Rackup::Handler::WEBrick
    original = handler.method(:run)
    handler.define_singleton_method(:run) do |app, opts, &blk|
      captured = opts
      blk&.call(fake)
    end
    begin
      Citri::Dashboard::Server.bind_server(nil, 8123, '0.0.0.0') do |_webrick, port|
        assert_equal 8123, port
      end
    ensure
      handler.define_singleton_method(:run, original)
    end
    assert_equal '0.0.0.0', captured[:Host]
  end
end

# P5 hotfix 10 (PO-validated): the listen port is conf-driven. CITRI_PORT is a
# new OPTIONAL key; precedence is CLI (--port / --set) > conf > default 8080.
# `serve --set KEY=VALUE` (repeatable) overrides ANY conf key (KEYS + OPTIONAL)
# for the invocation; an unknown key errors listing the valid ones. A key given
# twice via --set: last wins (documented arbitrage).
class ServerHotfix10PortTest < Minitest::Test
  include ControlTestHelpers

  def setup
    @dir = Dir.mktmpdir('citri-hf10-test')
    @conf = File.join(@dir, 'server.conf')
    File.write(@conf, <<~CONF)
      CITRI_USER='deploy'
      CITRI_DIR='#{@dir}'
      CITRI_ALLOWED_HOST='127.0.0.1'
      CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
      CITRI_SERVER_SOCKET='#{@dir}/monolith.sock'
      CITRI_SERVER_TOKEN_FILE='#{@dir}/token'
      CITRI_SERVER_AUDIT_LOG='#{@dir}/audit.jsonl'
      CITRI_API_KEY='tok-aaaa-1234'
    CONF
    File.write(File.join(@dir, 'token'), TOKEN)
    File.chmod(0o600, File.join(@dir, 'token'))
    @supervisor = ServerServeMonolithTest::FakeSupervisor.new
    @out = StringIO.new
    @err = StringIO.new
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  # Deterministic precedence seam: --set/--port CLI > conf > default 8080.
  # (Blocking-mode serve would hang the suite; the resolved-port helper is the
  # contract the ephemeral serve path consumes.)
  def test_resolved_port_precedence_cli_over_conf_over_default
    assert_equal 8080, Citri::Dashboard::Server.resolved_port({}, {})
    assert_equal 18080, Citri::Dashboard::Server.resolved_port({ 'CITRI_PORT' => '18080' }, {})
    assert_equal 9090, Citri::Dashboard::Server.resolved_port({ 'CITRI_PORT' => '18080' }, { 'port' => '9090' })
    assert_equal 9090, Citri::Dashboard::Server.resolved_port({}, { 'port' => '9090' })
    # empty conf value = absent (OPTIONAL contract)
    assert_equal 8080, Citri::Dashboard::Server.resolved_port({ 'CITRI_PORT' => '' }, {})
  end

  def test_resolved_port_rejects_invalid_values
    err = assert_raises(Citri::Dashboard::Config::Error) do
      Citri::Dashboard::Server.resolved_port({ 'CITRI_PORT' => 'not-a-port' }, {})
    end
    assert_match(/CITRI_PORT/, err.message)
    assert_match(/1-65535/, err.message)

    err = assert_raises(Citri::Dashboard::Config::Error) do
      Citri::Dashboard::Server.resolved_port({}, { 'port' => '70000' })
    end
    assert_match(/port/, err.message)
    assert_match(/1-65535/, err.message)
  end

  def test_conf_with_overrides_rejects_unknown_key_and_lists_valid_keys
    err = assert_raises(Citri::Dashboard::Config::Error) do
      Citri::Dashboard::Server.conf_with_overrides({ 'CITRI_USER' => 'deploy' }, { 'CITRI_NOPE' => '1' })
    end
    assert_match(/unknown key CITRI_NOPE/, err.message)
    %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PORT CITRI_API_KEY].each do |k|
      assert_includes err.message, k
    end
  end

  def test_set_overrides_merge_into_the_conf
    conf = { 'CITRI_PORT' => '18080', 'CITRI_SERVER_SOCKET' => '/tmp/a.sock' }
    values = Citri::Dashboard::Server.conf_with_overrides(conf,
                                                     { 'CITRI_PORT' => '18090',
                                                       'CITRI_SERVER_SOCKET' => '/tmp/b.sock' })
    assert_equal '18090', values['CITRI_PORT']
    assert_equal '/tmp/b.sock', values['CITRI_SERVER_SOCKET']
  end

  # Repeated --set for the same key: last wins (documented arbitrage), through
  # the real CLI parser.
  def test_parse_options_set_collects_pairs_last_wins
    opts, err = Citri::Dashboard::Server.parse_options(
      ['--set', 'CITRI_PORT=18091', '--set', 'CITRI_PORT=18092', '--conf', 'x']
    )
    assert_nil err
    assert_equal({ 'CITRI_PORT' => '18092' }, opts['set'])
    assert_equal 'x', opts['conf']
  end

  def test_parse_options_set_requires_key_value
    _opts, err = Citri::Dashboard::Server.parse_options(['--set', 'novalue'])
    refute_nil err
  end

  # End-to-end: serve WITHOUT --port, conf carries CITRI_PORT — the server
  # binds exactly that port. Ephemeral mode cannot be used here (it would
  # reserve a random port), so we spy the WEBrick handler: it records the
  # Port the real bind path would use, then returns immediately.
  def test_serve_without_port_flag_binds_the_conf_port
    File.write(@conf, "CITRI_PORT='18080'\n", mode: 'a')
    captured = spy_bind do
      code = Citri::Dashboard::Server.cli(
        ['serve', '--conf', @conf], stdout: @out, stderr: @err, supervisor: @supervisor
      )
      assert_equal 0, code, @err.string
    end
    assert_equal 18080, captured[:Port], "serve ignored CITRI_PORT: #{captured.inspect}"
    assert_equal '127.0.0.1', captured[:Host]
  end

  # --port wins over CITRI_PORT, end-to-end through the ephemeral path.
  def test_cli_port_beats_conf_port
    File.write(@conf, "CITRI_PORT='18080'\n", mode: 'a')
    code = Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf, '--port', '0'], stdout: @out, stderr: @err, supervisor: @supervisor
    )
    assert_equal 0, code, @err.string
    port = @out.string[/127\.0\.0\.1:(\d+)/, 1]&.to_i
    refute_nil port, "no bound port printed: #{@out.string.inspect}"
    refute_equal 18080, port, '--port 0 must win over CITRI_PORT'
  end

  # --set end-to-end: overrides a conf key (CITRI_PORT) and a KEYS entry
  # (CITRI_SERVER_SOCKET — the daemon must come up on the OVERRIDDEN socket).
  def test_set_overrides_conf_keys_end_to_end
    File.write(@conf, "CITRI_PORT='18080'\n", mode: 'a')
    override_sock = File.join(@dir, 'override.sock')
    sock_exists = nil
    captured = spy_bind(->(_opts) { sock_exists = File.socket?(override_sock) }) do
      code = Citri::Dashboard::Server.cli(
        ['serve', '--conf', @conf, '--set', 'CITRI_PORT=18090', '--set', "CITRI_SERVER_SOCKET=#{override_sock}"],
        stdout: @out, stderr: @err, supervisor: @supervisor
      )
      assert_equal 0, code, @err.string
    end
    assert_equal 18090, captured[:Port], "--set CITRI_PORT did not override: #{captured.inspect}"
    assert sock_exists, '--set must override the conf socket path (daemon on the overridden path)'
  end

  # Error surfaces through the CLI: unknown --set key and invalid ports.
  # (spy_bind keeps the error paths from ever reaching a real blocking listener.)
  def test_cli_set_unknown_key_errors_and_lists_valid_keys
    code = spy_bind { Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf, '--set', 'CITRI_NOPE=1'], stdout: @out, stderr: @err, supervisor: @supervisor
    ) }
    refute_equal 0, code
    assert_match(/unknown key CITRI_NOPE/, @err.string)
    %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PORT CITRI_API_KEY].each do |k|
      assert_includes @err.string, k
    end
  end

  def test_cli_invalid_conf_port_errors
    File.write(@conf, "CITRI_PORT='not-a-port'\n", mode: 'a')
    code = spy_bind { Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf], stdout: @out, stderr: @err, supervisor: @supervisor
    ) }
    refute_equal 0, code
    assert_match(/CITRI_PORT/, @err.string)
    assert_match(/1-65535/, @err.string)
  end

  def test_cli_invalid_cli_port_errors
    code = spy_bind { Citri::Dashboard::Server.cli(
      ['serve', '--conf', @conf, '--port', '70000'], stdout: @out, stderr: @err, supervisor: @supervisor
    ) }
    refute_equal 0, code
    assert_match(/port/, @err.string)
    assert_match(/1-65535/, @err.string)
  end

  def test_usage_documents_set_and_port
    code = Citri::Dashboard::Server.cli(['--help'], stdout: @out, stderr: @err)
    assert_equal 0, code
    assert_match(/--set KEY=VALUE/, @out.string)
    assert_match(/CITRI_PORT/, @out.string)
  end

  # --- installer alignment: the port lives in the conf, never a unit flag ---

  def test_install_writes_citri_port_into_the_generated_conf
    dir = Dir.mktmpdir('citri-hf10-install')
    out = StringIO.new
    orig = $stdout
    $stdout = out
    begin
      Citri::Dashboard::Server.install(
        user: 'deploy', dir: '/home/deploy/citri-server-live',
        allowed_host: '203.0.113.10,gpu-box.example.com',
        root: dir, token_file: File.join(dir, 'token'),
        conf_path: File.join(dir, 'server.conf'), port: '8081'
      )
      values = Citri::Dashboard::Config.load(File.join(dir, 'server.conf'))
      unit = File.read(File.join(dir, 'etc', 'systemd', 'system', 'citri-server.service'))
    ensure
      $stdout = orig
      FileUtils.remove_entry(dir) if dir && File.directory?(dir)
    end
    assert_equal '8081', values['CITRI_PORT']
    refute_match(/--port/, unit)
  end

  def test_install_rejects_invalid_port
    dir = Dir.mktmpdir('citri-hf10-install-bad')
    out = StringIO.new
    orig = $stdout
    $stdout = out
    begin
      err = assert_raises(Citri::Dashboard::Server::Error) do
        Citri::Dashboard::Server.install(
          user: 'deploy', dir: '/home/deploy/citri-server-live',
          allowed_host: '203.0.113.10,gpu-box.example.com',
          root: dir, token_file: File.join(dir, 'token'),
          conf_path: File.join(dir, 'server.conf'), port: 'abc'
        )
      end
      assert_match(/CITRI_PORT/, err.message)
      assert_match(/1-65535/, err.message)
    ensure
      $stdout = orig
      FileUtils.remove_entry(dir) if dir && File.directory?(dir)
    end
  end

  # Spy on Rackup::Handler::WEBrick.run: capture the opts the bind path
  # would use, never actually start a listener (the suite must not hang). The
  # optional probe runs at bind time, before serve tears the daemon down.
  def spy_bind(probe = nil)
    captured = nil
    fake = Object.new
    fake.define_singleton_method(:start) { nil }
    handler = Rackup::Handler::WEBrick
    original = handler.method(:run)
    handler.define_singleton_method(:run) do |_app, opts, &blk|
      captured = opts
      probe&.call(opts)
      blk&.call(fake, opts[:Port])
    end
    begin
      yield
    ensure
      handler.define_singleton_method(:run, original)
    end
    captured
  end
end
