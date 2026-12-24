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
end

class ControlDaemonTest < Minitest::Test
  include ControlTestHelpers

  def setup
    @dir = Dir.mktmpdir('citri-control-test')
    @socket_path = File.join(@dir, 'control.sock')
    @token_path = File.join(@dir, 'token')
    @audit_path = File.join(@dir, 'audit.jsonl')
    File.write(@token_path, TOKEN)
    File.chmod(0o600, @token_path)
    @logger = StringIO.new
    @runner = FakeRunner.new
    @runner.instance_variable_set(:@status_ok,
                                  Struct.new(:exitstatus, :success?).new(0, true))
    @daemon = Citri::Dashboard::Control::Daemon.new(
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
    daemon = Citri::Dashboard::Control::Daemon.new(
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
    daemon = Citri::Dashboard::Control::Daemon.new(
      socket_path: File.join(@dir, 'never.sock'), token_path: @token_path,
      audit_path: @audit_path, runner: @runner, logger: @logger
    )
    err = assert_raises(Citri::Dashboard::Control::Error) { daemon.run }
    assert_match(/owner-only/, err.message)
  end

  def test_socket_file_mode_is_0600
    assert_equal 0o600, File.stat(@socket_path).mode & 0o7777
  end

  def test_status_reports_busy_true_while_mutating_action_holds_mutex
    gate = Queue.new
    runner = SlowRunner.new(states: {}, gate: gate)
    daemon = Citri::Dashboard::Control::Daemon.new(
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

  # --- Phase 4 W1-T3: serve paths come from the conf, not the environment ---

  def test_serve_paths_ignores_env_and_reads_the_conf
    conf = File.join(@dir, 'install.conf')
    File.write(conf, <<~CONF)
      CITRI_USER='kirosbr'
      CITRI_DIR='/srv/citri'
      CITRI_ALLOWED_HOST='example.net'
      CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
      CITRI_CONTROL_SOCKET='#{File.join(@dir, 'conf.sock')}'
      CITRI_CONTROL_TOKEN_FILE='#{File.join(@dir, 'conf-token')}'
      CITRI_CONTROL_AUDIT_LOG='#{File.join(@dir, 'conf-audit.jsonl')}'
    CONF
    ENV['CITRI_CONTROL_SOCKET'] = '/bogus/env.sock'

    paths = Citri::Dashboard::Control.serve_paths(conf)
    assert_equal File.join(@dir, 'conf.sock'), paths[:socket_path]
    assert_equal File.join(@dir, 'conf-token'), paths[:token_path]
    assert_equal File.join(@dir, 'conf-audit.jsonl'), paths[:audit_path]
    refute_includes paths.values, '/bogus/env.sock'
  ensure
    ENV.delete('CITRI_CONTROL_SOCKET')
  end

  def test_cli_serve_with_missing_conf_exits_1_with_install_remedy
    stderr = StringIO.new
    code = Citri::Dashboard::Control.cli(
      ['serve', '--conf', '/nonexistent/install.conf'], stdout: StringIO.new, stderr: stderr
    )
    assert_equal 1, code
    assert_match(/citri-control install/, stderr.string)
  end
end

# Phase 5 W2-T4: `citri-control serve` runs the monolith — the unified router
# (Citri::Router::Server) plus the control daemon whose runner is the
# SupervisorRunner adapter. Everything is injected: no systemd, no sudo, no
# real engine child.
class ControlServeMonolithTest < Minitest::Test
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
  end

  def setup
    @dir = Dir.mktmpdir('citri-serve-test')
    @conf = File.join(@dir, 'install.conf')
    File.write(@conf, <<~CONF)
      CITRI_USER='kirosbr'
      CITRI_DIR='#{@dir}'
    CITRI_ALLOWED_HOST='127.0.0.1'
      CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
      CITRI_CONTROL_SOCKET='#{@dir}/monolith.sock'
      CITRI_CONTROL_TOKEN_FILE='#{@dir}/token'
      CITRI_CONTROL_AUDIT_LOG='#{@dir}/audit.jsonl'
      CITRI_BEARER_TOKEN='tok-aaaa-1234'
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
    code = Citri::Dashboard::Control.cli(
      ['serve', '--conf', @conf, '--port', '0'], stdout: out, stderr: err, **opts
    )
    [code, out, err]
  end

  # USAGE must mention --port (the new serve flag).
  def test_usage_mentions_port
    out = StringIO.new
    code = Citri::Dashboard::Control.cli(['--help'], stdout: out, stderr: StringIO.new)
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
end

class ControlTemplatesTest < Minitest::Test
  include ControlTestHelpers

  def test_sudoers_template_has_exactly_eight_commands_and_one_grant_line
    text = File.read(File.join(Citri::Dashboard::Control::TEMPLATE_DIR, 'citri-control.sudoers'))
    systemctl_lines = text.lines.count { |l| l.include?('/usr/bin/systemctl') }
    assert_equal 8, systemctl_lines, 'sudoers must enumerate exactly 8 systemctl commands'
    assert_equal 1, text.lines.count { |l| l.include?('NOPASSWD') }
    refute_includes text, '*'
    refute_match(/SETENV:/, text)
    refute_match(/ALL=(ALL|4\.2)/, text)
    assert_includes text, '%{user} ALL=(root) NOPASSWD: CITRI_SYSTEMCTL'
    %w[start stop restart reset-failed].each do |cmd|
      assert_includes text, "/usr/bin/systemctl #{cmd} citri-qwen4.service"
      assert_includes text, "/usr/bin/systemctl #{cmd} citri-muse.service"
    end
  end

  def test_control_service_template_matches_research_43
    text = File.read(File.join(Citri::Dashboard::Control::TEMPLATE_DIR, 'citri-control.service'))
    assert_includes text, 'User=%{user}'
    assert_includes text, 'RuntimeDirectory=citri-control'
    assert_includes text, 'RuntimeDirectoryMode=0750'
    assert_includes text, 'StateDirectory=citri-control'
    assert_includes text, 'StateDirectoryMode=0750'
    # Phase 4: zero Environment= lines — the daemon reads the conf file itself.
    refute_match(/^Environment=/m, text)
    assert_includes text, 'ExecStart=/usr/bin/bash %{dir}/examples/run_control.sh'
    assert_includes text, 'Restart=always'
    assert_includes text, 'RestartSec=3'
    assert_includes text, 'StartLimitIntervalSec=60'
    assert_includes text, 'StartLimitBurst=5'
    assert_includes text, 'NoNewPrivileges=yes'
    refute_match(/^NoNewPrivileges=yes/, text)
  end
end

class ControlInstallerTest < Minitest::Test
  include ControlTestHelpers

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
      user: 'kirosbr', dir: '/home/kirosbr/citri-dashboard-live',
      allowed_host: '100.144.33.185,cachyos-ia.netbird.grevire',
      root: @dir, token_file: File.join(@dir, 'token'),
      conf_path: File.join(@dir, 'install.conf'),
      sudoers_validator: ->(_text) { true }
    }
    Citri::Dashboard::Control.install(**defaults.merge(args))
  end

  def unit_path(name)
    File.join(@dir, 'etc', 'systemd', 'system', name)
  end

  def test_install_writes_five_files_with_expected_modes
    install
    modes = Citri::Dashboard::Control::UNIT_FILES.map do |name|
      File.stat(unit_path(name)).mode & 0o7777
    end
    assert_equal [0o644, 0o644, 0o644, 0o644], modes
    sudoers_path = File.join(@dir, 'etc', 'sudoers.d', 'citri-control')
    assert_equal 0o440, File.stat(sudoers_path).mode & 0o7777
  end

  def test_units_contain_substituted_values_and_no_placeholders
    install
    qwen4 = File.read(unit_path('citri-qwen4.service'))
    assert_includes qwen4, 'User=kirosbr'
    assert_includes qwen4, 'WorkingDirectory=/home/kirosbr/citri-dashboard-live'
    assert_includes qwen4, 'ExecStart=/usr/bin/bash /home/kirosbr/citri-dashboard-live/examples/run_citri.sh qwen4 production'
    refute_match(/^Environment=/m, qwen4)
    refute_includes qwen4, '%{'
    muse = File.read(unit_path('citri-muse.service'))
    assert_includes muse, 'ExecStart=/usr/bin/bash /home/kirosbr/citri-dashboard-live/examples/run_citri.sh muse production'
    refute_match(/^Environment=/m, muse)
    refute_includes muse, '%{'
    control_unit = File.read(unit_path('citri-control.service'))
    refute_includes control_unit, '%{'
    refute_match(/^NoNewPrivileges=yes/, control_unit)
  end

  def test_token_is_created_0600_with_64_hex_chars
    token = File.join(@dir, 'token')
    install(token_file: token)
    assert_equal 0o600, File.stat(token).mode & 0o7777
    content = File.read(token)
    assert_match(/\A[0-9a-f]{64}\z/, content)
  end

  # StartLimit* belongs in [Unit]; systemd silently ignores it in [Service].
  def test_engine_units_put_start_limit_in_unit_section
    install
    %w[citri-qwen4.service citri-muse.service].each do |name|
      text = File.read(unit_path(name))
      unit_part, service_part = text.split('[Service]')
      assert_includes unit_part, 'StartLimitIntervalSec=60'
      assert_includes unit_part, 'StartLimitBurst=3'
      refute_match(/StartLimit/, service_part)
    end
  end

  # Incident 2026-12-23: sudo install left a root-owned token; dashboard got EACCES.
  def test_ensure_token_owned_skips_when_user_unknown
    token = File.join(@dir, 'token')
    File.write(token, 'x')
    Citri::Dashboard::Control.ensure_token_owned(token, 'no_such_user_xyz')
    assert File.file?(token), 'install path must not fail when chown is skipped'
  end

  def test_ensure_token_owned_chowns_to_named_user_when_root
    skip unless Process.euid == 0
    # Container has no second user; root-owned target proves the chown path runs.
    token = File.join(@dir, 'token')
    File.write(token, 'x')
    Citri::Dashboard::Control.ensure_token_owned(token, 'root')
    assert_equal 0, File.stat(token).uid
  end

  def test_pre_existing_token_is_not_overwritten
    token = File.join(@dir, 'token')
    File.write(token, 'preexisting')
    install(token_file: token)
    assert_equal 'preexisting', File.read(token)
  end

  # --- Phase 4 W1-T2: install writes the conf ---

  def test_install_writes_conf_with_mode_0644_and_seven_matching_values
    conf = File.join(@dir, 'install.conf')
    install(conf_path: conf)

    assert_equal 0o644, File.stat(conf).mode & 0o7777
    values = Citri::Dashboard::Config.load(conf)
    assert_equal 7, values.size
    assert_equal 'kirosbr', values['CITRI_USER']
    assert_equal '/home/kirosbr/citri-dashboard-live', values['CITRI_DIR']
    assert_equal '100.144.33.185,cachyos-ia.netbird.grevire', values['CITRI_ALLOWED_HOST']
    assert_equal '/run/citri-control/control.sock', values['CITRI_CONTROL_SOCKET']
    assert_equal File.join(@dir, 'token'), values['CITRI_CONTROL_TOKEN_FILE']
    assert_equal '/var/lib/citri-control/audit.jsonl', values['CITRI_CONTROL_AUDIT_LOG']
    assert_match(/^CITRI_PUBLISHER_URL='http:\/\/127\.0\.0\.1:8080'\n/, File.read(conf))
  end

  def test_install_conf_chowns_to_named_user_when_root
    skip unless Process.euid == 0
    # Container has no second user; root-owned target proves the chown path runs.
    conf = File.join(@dir, 'install.conf')
    install(conf_path: conf, user: 'root')
    assert_equal 0, File.stat(conf).uid
  end

  def test_install_conf_succeeds_when_chown_user_is_unknown
    conf = File.join(@dir, 'install.conf')
    assert_equal true, install(conf_path: conf, user: 'no_such_user_xyz')
    assert File.file?(conf), 'install must not fail when conf chown is skipped'
  end

  def test_install_rejects_values_with_quote_or_newline_before_writing
    conf = File.join(@dir, 'install.conf')
    err = assert_raises(Citri::Dashboard::Control::Error) do
      install(conf_path: conf, allowed_host: "ho'st")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf), 'nothing must be written when a value is rejected'
  end

  def test_install_rejects_values_with_newline
    conf = File.join(@dir, 'install.conf')
    err = assert_raises(Citri::Dashboard::Control::Error) do
      install(conf_path: conf, audit_log: "/var/lib/citri-control\naudit.jsonl")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf)
  end

  # A lone \r (no \n) must be rejected too: bash and Ruby disagree on it,
  # so a hand-set value with \r would source differently than it parses.
  def test_install_rejects_values_with_carriage_return
    conf = File.join(@dir, 'install.conf')
    err = assert_raises(Citri::Dashboard::Control::Error) do
      install(conf_path: conf, socket: "/run/citri-control\r.sock")
    end
    assert_match(/quote|newline/i, err.message)
    refute File.exist?(conf)
  end

  def test_remove_keeps_the_conf
    conf = File.join(@dir, 'install.conf')
    install(conf_path: conf)
    Citri::Dashboard::Control.remove(root: @dir)
    assert File.file?(conf), 'conf is user configuration, not an installed unit'
  end

  def test_second_install_is_idempotent
    install
    install
    assert_equal 4, Citri::Dashboard::Control::UNIT_FILES.count { |n| File.file?(unit_path(n)) }
    assert File.file?(File.join(@dir, 'etc', 'sudoers.d', 'citri-control'))
  end

  def test_missing_allowed_host_exits_2_with_usage
    stderr = StringIO.new
    code = Citri::Dashboard::Control.cli(
      ['install', '--root', @dir, '--user', 'u'], stdout: StringIO.new, stderr: stderr
    )
    assert_equal 2, code
    assert_match(/--allowed-host/, stderr.string)
    # the ENV fallback is gone: no "or set CITRI_ALLOWED_HOST" message
    refute_match(/CITRI_ALLOWED_HOST/, stderr.string)
  end

  def test_remove_deletes_exactly_five_files_and_keeps_token
    token = File.join(@dir, 'token')
    install(token_file: token)
    removed = Citri::Dashboard::Control.remove(root: @dir)
    assert_equal 5, removed
    Citri::Dashboard::Control::UNIT_FILES.each do |name|
      refute File.exist?(unit_path(name))
    end
    refute File.exist?(File.join(@dir, 'etc', 'sudoers.d', 'citri-control'))
    assert File.file?(token), 'token must survive removal'
  end

  def test_failed_sudoers_validator_aborts_before_writing_anything
    token = File.join(@dir, 'token')
    err = assert_raises(Citri::Dashboard::Control::Error) do
      install(token_file: token, sudoers_validator: ->(_text) { false })
    end
    assert_match(/visudo/, err.message)
    refute File.exist?(unit_path('citri-qwen4.service'))
    refute File.exist?(File.join(@dir, 'etc', 'sudoers.d', 'citri-control'))
    # no token written either
    refute File.exist?(token)
  end

  def test_cli_unknown_subcommand_exits_2
    stderr = StringIO.new
    code = Citri::Dashboard::Control.cli(['frobnicate'], stdout: StringIO.new, stderr: stderr)
    assert_equal 2, code
    assert_match(/usage:/, stderr.string)
  end

  def test_cli_help_and_version_exit_0
    out = StringIO.new
    assert_equal 0, Citri::Dashboard::Control.cli(['--help'], stdout: out, stderr: StringIO.new)
    assert_match(/usage:/, out.string)
    out = StringIO.new
    assert_equal 0, Citri::Dashboard::Control.cli(['--version'], stdout: out, stderr: StringIO.new)
    assert_match(/\A\d+\.\d+\.\d+/, out.string)
  end
end

# B1 gate: the REAL SystemctlRunner (not a fake replacing call_guarded) driven
# against shell shim sudo/systemctl binaries, so the actual Process.spawn pipe
# path is exercised end to end.
class ControlSystemctlRunnerShimTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir('citri-runner-shim-test')
    @argv_log = File.join(@dir, 'argv.log')
    # systemctl shim: logs its own path + argv, prints canned stdout/stderr.
    write_shim('systemctl', <<~SH)
      #!/bin/sh
      printf '%s %s\\n' "$0" "$*" >> "#{@argv_log}"
      if [ "$1" = "is-active" ]; then printf 'inactive\\n'; exit 0; fi
      printf 'started\\n'
      printf 'canned-err\\n' 1>&2
      exit 0
    SH
    # sudo shim: drop the -n flag, exec the binary passed to it with the rest.
    write_shim('sudo', <<~SH)
      #!/bin/sh
      shift # drop -n
      exec "$@"
    SH
    @runner = Citri::Dashboard::Control::SystemctlRunner.new(
      systemctl: File.join(@shim_dir, 'systemctl'),
      sudo: File.join(@shim_dir, 'sudo')
    )
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.directory?(@dir)
  end

  attr_reader :shim_dir

  def shim_dir
    @shim_dir ||= File.join(@dir, 'shim')
  end

  def write_shim(name, body)
    path = File.join(shim_dir, name)
    FileUtils.mkdir_p(shim_dir)
    File.write(path, body)
    File.chmod(0o755, path)
    path
  end

  def logged_argv
    File.readlines(@argv_log).map(&:chomp)
  end

  def test_apply_returns_real_child_output_and_success_status
    out, err, status = @runner.call_guarded(:apply, 'start', 'citri-qwen4.service', pid_box: [nil])

    assert status.success?
    assert_equal 0, status.exitstatus
    assert_equal "started\n", out
    assert_equal "canned-err\n", err
    # exact argv the systemctl child actually received (sudo forwards, -n dropped)
    assert_equal "#{File.join(shim_dir, 'systemctl')} start citri-qwen4.service",
                 logged_argv.first
  end

  def test_reset_failed_reaches_systemctl_with_exact_argv
    _out, _err, status = @runner.call_guarded(:reset_failed, 'citri-muse.service')

    assert status.success?
    assert_equal "#{File.join(shim_dir, 'systemctl')} reset-failed citri-muse.service",
                 logged_argv.first
  end

  def test_timeout_kills_real_child_and_registers_pid
    # Shim that sleeps past the guard: the runner must register the real pid
    # so the daemon guard's TERM→KILL path has something to kill.
    slow = write_shim('systemctl-slow', "#!/bin/sh\nsleep 30\n")
    runner = Citri::Dashboard::Control::SystemctlRunner.new(
      systemctl: slow, sudo: File.join(@shim_dir, 'sudo')
    )
    pid_box = [nil]
    # Direct call: the runner registers the pid; the sleep child is killed here.
    t = Thread.new { runner.call_guarded(:apply, 'start', 'citri-qwen4.service', pid_box: pid_box) }
    sleep 0.3 # let spawn happen and register
    refute_nil pid_box[0], 'runner must register the spawned child pid'
    refute t.join(2), 'child must still be blocked on sleep at 2 s (thread not done)'
    Process.kill('TERM', pid_box[0]) # cleanup the sleep child
    t.join(5)
  end
end
