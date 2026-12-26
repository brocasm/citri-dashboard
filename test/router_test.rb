# frozen_string_literal: true

require 'test_helper'
require 'citri/router'
require_relative 'sse_test' # FakeStream

# W2-T2: Router dispatch + Forwarder relay. No real sockets: `http_factory`
# injected (proxy_test pattern), fake supervisor/forwarder/dashboard.
class RouterTest < Minitest::Test
  CATALOG = {
    'muse' => { ru: 'examples/config_muse.ru', models: ['muse'] },
    'qwen4' => { ru: 'examples/config_qwen4.ru', models: ['qwen3-32b'] }
  }.freeze

  # Supervisor stand-in: backend => entry, mounted = first ready. `counted`
  # records backends routed through count_request (HF15).
  class FakeSupervisor
    attr_reader :counted

    def initialize(engines = {})
      @engines = engines
      @counted = []
    end

    def status(backend)
      entry = @engines[backend]
      entry&.dup
    end

    def mounted
      @engines.find { |_name, entry| entry[:state] == 'ready' }
    end

    def statuses
      @engines.transform_values(&:dup)
    end

    def count_request(backend)
      @counted << backend
    end
  end

  # Supervisor stand-in for auto_switch (HF14 behavioral): switch() records
  # the backend and really mounts it (others stopped) so the router's
  # post-switch status read sees a ready engine with its port.
  class SwitchRecordingSupervisor
    attr_reader :switches

    def initialize(engines, ports)
      @engines = engines
      @ports = ports # backend => port it gets when switched to
      @switches = []
    end

    def status(backend)
      entry = @engines[backend]
      entry&.dup
    end

    def mounted
      @engines.find { |_name, entry| entry[:state] == 'ready' }
    end

    def switch(backend)
      @switches << backend
      @engines.each_value do |entry|
        entry[:state] = 'stopped'
        entry[:port] = nil
      end
      entry = @engines[backend]
      entry[:state] = 'ready'
      entry[:port] = @ports.fetch(backend)
      { ok: true, code: nil }
    end
  end

  # Forwarder stand-in: records (host, port, path, method, body, stream).
  class FakeForwarder
    attr_reader :calls

    def initialize(response = [200, { 'content-type' => 'application/json' }, ['{"ok":true}']])
      @response = response
      @calls = []
    end

    def forward(port, path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
      @calls << { host: host, port: port, path: path, method: method, body: body, stream: stream }
      @response
    end
  end

  # Engine stand-in: records requests, replies with canned frames.
  class FakeUpstream
    attr_reader :requests, :finished

    def initialize(frames, code: '200', headers: {})
      @frames = frames
      @code = code
      @headers = headers
      @requests = []
      @finished = false
    end

    def request(req)
      @requests << req
      reply = FakeReply.new(@code, @headers, @frames)
      yield reply if block_given?
      reply
    end

    def finish
      @finished = true
    end

    def finished?
      @finished
    end
  end

  class FakeReply
    attr_reader :code

    def initialize(code, headers, frames)
      @code = code
      @headers = headers
      @frames = frames
    end

    def each_header
      @headers.each { |name, value| yield name, value }
    end

    def body
      @frames.join
    end

    def read_body
      @frames.each { |frame| yield frame }
    end
  end

  def build_server(**opts)
    supervisor = opts.delete(:supervisor) || FakeSupervisor.new
    forwarder = opts.delete(:forwarder) || FakeForwarder.new
    dashboard = opts.delete(:dashboard) || ->(_env) { [200, { 'content-type' => 'text/html' }, ['<html>monitor</html>']] }
    Citri::Router::Server.new(catalog: opts.delete(:catalog) || CATALOG,
                              supervisor: supervisor, dashboard: dashboard,
                              forwarder: forwarder, **opts)
  end

  def env_for(path, method: 'GET', host: '127.0.0.1:8082', body: '')
    {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'HTTP_HOST' => host,
      'CONTENT_TYPE' => 'application/json',
      'rack.input' => StringIO.new(body),
      'rack.errors' => StringIO.new
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    out
  end

  # --- HostGuard on every route ---

  def test_bad_host_is_400_on_every_route
    server = build_server
    %w[/monitor /monitor/_app/x.js /dashboard /metrics /metrics/stream
       /control/status /v1/models /v1/chat/completions /nope].each do |path|
      status, headers, body = server.call(env_for(path, host: 'evil.example.com'))
      assert_equal 400, status, path
      assert_equal 'text/plain', headers['content-type']
    end
  end

  # --- /monitor* delegates unmodified ---

  def test_monitor_delegates_with_unmodified_path_info
    calls = []
    dashboard = ->(env) { calls << env; [200, { 'content-type' => 'text/html' }, ['<html>m</html>']] }
    server = build_server(dashboard: dashboard)
    res = Rack::MockRequest.new(server).get('/monitor/_app/index.js', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_equal '/monitor/_app/index.js', calls.last['PATH_INFO']
    res = Rack::MockRequest.new(server).get('/monitor', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_equal '/monitor', calls.last['PATH_INFO']
  end

  # --- /dashboard -> 302 /monitor ---

  def test_dashboard_redirects_to_monitor
    server = build_server
    res = Rack::MockRequest.new(server).get('/dashboard', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 302, res.status
    assert_equal '/monitor', res['location']
  end

  # --- HF-LOGIN-FIX: login/logout belongs to Session, not a 501 stub ---

  # No token (dev/test wiring): Session lets every route through, so the route
  # falls to the normal dispatch. This is the RED of the bug: L56 intercepted
  # /dashboard/login|logout here and answered 501 (container e2e: GET/POST 501).
  def test_login_without_session_is_not_a_501_stub
    server = build_server
    %w[/dashboard/login /dashboard/logout].each do |path|
      status, _headers, body = server.call(env_for(path, method: 'POST'))
      refute_equal 501, status, path
      assert_equal({ 'error' => 'not found' }, JSON.parse(read_body(body)))
    end
  end

  # Token configured: Session owns the route — GET serves the login form/page
  # (200), POST with a valid token mints the cookie (302 + set-cookie). Empty
  # build_root keeps the inline fallback form (the committed build has no
  # login.html; HF13 serves it when present — covered by router_session_test).
  def test_login_with_session_serves_form_and_mints_cookie
    Dir.mktmpdir('citri-login-empty') do |root|
      server = build_server(session: Citri::Router::Session.new(token: 'tok-aaaa', clock: FakeClock.new,
                                                                build_root: root))
      status, headers, body = server.call(env_for('/dashboard/login'))
      assert_equal 200, status
      assert_equal 'text/html; charset=utf-8', headers['content-type']
      html = body.is_a?(Array) ? body.join : body.to_s
      assert_match(/<form method="post">/, html)
      refute_includes html, 'tok-aaaa'
      post_env = env_for('/dashboard/login', method: 'POST', body: 'token=tok-aaaa')
      post_env['CONTENT_TYPE'] = 'application/x-www-form-urlencoded'
      status, headers, = server.call(post_env)
      assert_equal 302, status
      assert_equal '/monitor', headers['location']
      cookies = Array(headers['set-cookie'])
      refute_empty cookies
      assert_match(/\Acitri_session=[0-9a-f]{64};/, cookies.first)
    end
  end

  # POST with a wrong token is refused by Session (401, no cookie).
  def test_login_with_session_refuses_wrong_token
    server = build_server(session: Citri::Router::Session.new(token: 'tok-aaaa', clock: FakeClock.new))
    status, headers, body = server.call(env_for('/dashboard/login', method: 'POST',
                                                body: 'token=nope'))
    assert_equal 401, status
    assert_empty Array(headers['set-cookie'])
    assert_equal({ 'error' => 'unauthorized', 'code' => 'unauthorized' }, JSON.parse(read_body(body)))
  end

  # --- session hook (W2-T3 will plug Session in) ---

  def test_session_hook_denies_unauthorized
    server = build_server(session: ->(_env) { false })
    status, _headers, body = server.call(env_for('/monitor'))
    assert_equal 401, status
    assert_equal({ 'error' => 'unauthorized', 'code' => 'unauthorized' }, JSON.parse(read_body(body)))
  end

  # --- /v1/models: catalog union, no engine ---

  def test_v1_models_lists_catalog_union_without_engine
    forwarder = FakeForwarder.new
    server = build_server(forwarder: forwarder)
    status, _headers, body = server.call(env_for('/v1/models'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal 'list', parsed['object']
    assert_equal [{ 'id' => 'muse' }, { 'id' => 'qwen3-32b' }], parsed['data']
    assert_empty forwarder.calls, 'no engine must be contacted for /v1/models'
  end

  # --- /v1/chat/completions routing ---

  def test_known_model_forwards_to_its_engine
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    body = '{"model":"muse","messages":[]}'
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: body))
    assert_equal 200, status
    call = forwarder.calls.fetch(0)
    assert_equal '127.0.0.1', call[:host]
    assert_equal 9123, call[:port]
    assert_equal '/v1/chat/completions', call[:path]
    assert_equal 'POST', call[:method]
    assert_equal body, call[:body]
  end

  def test_unknown_model_forwards_to_mounted_engine
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost"}'))
    assert_equal 9130, forwarder.calls.fetch(0)[:port]
  end

  # --- HF15: per-backend counter + enriched /control/status payload ---

  def test_routed_completion_counts_requests_for_its_backend
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
      'muse' => { state: 'ready', port: 9123, models: ['muse'] }
    )
    server = build_server(supervisor: supervisor)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse","messages":[]}'))
    assert_equal ['muse'], supervisor.counted
  end

  def test_fallback_completion_counts_for_the_serving_backend
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost","messages":[]}'))
    assert_equal ['qwen4'], supervisor.counted
  end

  def test_control_status_enriches_backends_with_port_requests_uptime
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true },
                   { 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'inactive', 'active' => false }] }
    end
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: Time.now.to_i - 60, requests: 5 },
      'muse' => { state: 'stopped', port: nil, started_at: nil, requests: 2 }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    qwen4 = parsed['backends'].find { |b| b['backend'] == 'qwen4' }
    muse = parsed['backends'].find { |b| b['backend'] == 'muse' }
    assert_equal 9130, qwen4['port']
    assert_equal '127.0.0.1', qwen4['ip']
    assert_equal 5, qwen4['requests']
    assert_equal 60, qwen4['uptime']
    assert_nil muse['port']
    assert_equal 2, muse['requests']
    assert_nil muse['uptime'], 'no started_at => no uptime, never fabricated'
  end

  # P5-D9: /control/status must report publisher_reachable from the active
  # engine's supervisor state (`ready`), never by probing the router's own port.
  def test_control_status_publisher_reachable_true_when_mounted_engine_is_ready
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130 })
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    assert_equal true, JSON.parse(read_body(body))['publisher_reachable']
  end

  def test_control_status_publisher_reachable_false_when_no_mounted_engine
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'inactive', 'active' => false }] }
    end
    [FakeSupervisor.new, FakeSupervisor.new('qwen4' => { state: 'starting', port: 9130 })].each do |supervisor|
      server = build_server(supervisor: supervisor, server_handler: bridge)
      status, _headers, body = server.call(env_for('/control/status'))
      assert_equal 200, status
      assert_equal false, JSON.parse(read_body(body))['publisher_reachable']
    end
  end

  def test_control_status_without_supervisor_table_is_unchanged
    bridge = ->(_action, _backend, _confirm) { { ok: true, action: 'status', backends: [] } }
    supervisor = FakeSupervisor.new
    def supervisor.statuses; raise 'not implemented'; end
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    # HF17 adds `queued` and P5-D9 adds `publisher_reachable` on top of the untouched payload.
    assert_equal({ 'ok' => true, 'action' => 'status', 'backends' => [], 'queued' => 0,
                   'publisher_reachable' => false }, JSON.parse(read_body(body)))
  end

  def test_unknown_model_without_mounted_engine_is_503
    server = build_server
    status, _headers, body = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost"}'))
    assert_equal 503, status
    assert_equal({ 'error' => 'model_not_loaded', 'code' => 'model_not_loaded' }, JSON.parse(read_body(body)))
  end

  def test_busy_strict_refuses_when_another_model_is_mounted
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder, busy_strict: true)
    status, _headers, body = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 409, status
    assert_equal({ 'error' => 'busy', 'code' => 'busy' }, JSON.parse(read_body(body)))
    assert_empty forwarder.calls, 'busy must stop nothing and forward nothing'
  end

  # --- HF14: /control/settings (GET state, PUT hot-toggle + persistence) ---

  def test_control_settings_get_returns_flags
    server = build_server(busy_strict: true)
    status, _headers, body = server.call(env_for('/control/settings'))
    assert_equal 200, status
    assert_equal({ 'busy_strict' => true, 'auto_switch' => false }, JSON.parse(read_body(body)))
  end

  def test_control_settings_put_changes_flags_hot_and_persists
    persisted = []
    server = build_server(settings_persist: ->(flags) { persisted << flags })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                 body: '{"busy_strict":true,"auto_switch":true}'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal true, parsed['busy_strict']
    assert_equal true, parsed['auto_switch']
    # runtime applied: a follow-up GET reflects the new values
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal({ 'busy_strict' => true, 'auto_switch' => true }, JSON.parse(read_body(body2)))
    assert_equal([{ busy_strict: true, auto_switch: true }], persisted)
  end

  def test_control_settings_put_without_json_is_415
    server = build_server
    env = env_for('/control/settings', method: 'PUT', body: 'busy_strict=true')
    env['CONTENT_TYPE'] = 'text/plain'
    status, _headers, body = server.call(env)
    assert_equal 415, status
    assert_equal({ 'error' => 'unsupported media type', 'code' => 'unsupported_media_type' },
                 JSON.parse(read_body(body)))
  end

  def test_control_settings_persistence_refusal_maps_to_500
    server = build_server(settings_persist: ->(_flags) { raise Citri::Dashboard::Config::Error, 'no write permission' })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                 body: '{"busy_strict":true}'))
    assert_equal 500, status
    assert_equal 'conf write failed', JSON.parse(read_body(body))['error']
  end

  def test_control_settings_unauthenticated_is_401
    server = build_server(session: ->(_env) { false })
    %w[GET PUT].each do |method|
      status, = server.call(env_for('/control/settings', method: method, body: '{}'))
      assert_equal 401, status, method
    end
  end

  # --- HF14: auto_switch reroutes requests behaviorally ---

  def test_auto_switch_routes_request_to_requested_engine
    forwarder = FakeForwarder.new
    supervisor = SwitchRecordingSupervisor.new(
      { 'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
        'muse' => { state: 'stopped', port: nil, models: ['muse'] } },
      { 'muse' => 9123 }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder, auto_switch: true)
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 200, status
    assert_equal ['muse'], supervisor.switches, 'auto_switch must switch to the requested engine'
    call = forwarder.calls.fetch(0)
    assert_equal 9123, call[:port], 'request must be served by the switched engine'
  end

  def test_auto_switch_off_keeps_fallback_routing
    forwarder = FakeForwarder.new
    supervisor = SwitchRecordingSupervisor.new(
      { 'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
        'muse' => { state: 'stopped', port: nil, models: ['muse'] } },
      { 'muse' => 9123 }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder, auto_switch: false)
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 200, status
    assert_empty supervisor.switches, 'auto_switch off must not switch engines'
    assert_equal 9130, forwarder.calls.fetch(0)[:port], 'mounted engine serves the fallback'
  end

  # --- /metrics + /metrics/stream relay to the active engine port ---

  def test_metrics_relay_to_mounted_engine_port
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/metrics'))
    server.call(env_for('/metrics/stream'))
    assert_equal [{ host: '127.0.0.1', port: 9130, path: '/metrics', method: 'GET', body: nil, stream: false },
                  { host: '127.0.0.1', port: 9130, path: '/metrics/stream', method: 'GET', body: nil, stream: true }],
                 forwarder.calls
  end

  # --- HF17: router queued-requests counter -----------------------------------
  # Honest approximation of the queue: completions accepted but not finished
  # yet. The real queue lives engine-side (citri-core SLOT); this counter
  # cannot see it. Exposed via /control/status.

  def test_queued_count_starts_at_zero
    server = build_server
    assert_equal 0, server.queued_count
  end

  # Forwarder stand-in that blocks inside forward() until released, so the
  # queued counter can be observed while a completion is in flight.
  class BlockingForwarder
    def initialize(entered, release)
      @entered = entered
      @release = release
    end

    def forward(_port, _path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
      @entered.push(:in_flight)
      @release.pop
      [200, { 'content-type' => 'application/json' }, ['{"ok":true}']]
    end
  end

  def test_queued_count_increments_while_forward_in_flight_and_returns_to_zero
    entered = Queue.new
    release = Queue.new
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      forwarder: BlockingForwarder.new(entered, release)
    )
    worker = Thread.new { server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"qwen3-32b"}')) }
    entered.pop             # forward is in flight
    assert_equal 1, server.queued_count
    release.push(:go)
    worker.join             # ensure ran; counter back to 0
    assert_equal 0, server.queued_count
  end

  def test_queued_count_exposed_on_control_status
    control = ->(_action, _backend, _confirm) { { ok: true } }
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      server_handler: control
    )
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    assert_equal 0, JSON.parse(read_body(body))['queued']
  end

  def test_queued_count_returns_to_zero_on_refused_completions
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      busy_strict: true
    )
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 0, server.queued_count
  end

  # --- Forwarder: stream relay byte-for-byte ---

  FRAMES = [": keepalive\n\n", "data: {\"choices\":[]}\n\n", "data: [DONE]\n\n"].freeze

  def build_forwarder(frames, code: '200', headers: {}, **opts)
    upstream = FakeUpstream.new(frames, code: code, headers: headers)
    factory_opts = []
    factory = lambda { |host, port, open_timeout:, read_timeout:|
      factory_opts << { host: host, port: port, open_timeout: open_timeout, read_timeout: read_timeout }
      upstream
    }
    forwarder = Citri::Router::Forwarder.new(http_factory: factory)
    [forwarder, upstream, factory_opts]
  end

  def test_stream_relays_frames_byte_for_byte
    forwarder, upstream, factory_opts = build_forwarder(FRAMES)
    status, headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                              method: 'POST', body: '{"model":"muse","stream":true}', stream: true)
    assert_equal 200, status
    assert_equal 'text/event-stream', headers['content-type']
    assert_equal 'no', headers['x-accel-buffering']
    refute_includes headers.keys, 'content-length'
    stream = FakeStream.new
    body.call(stream)
    assert_equal FRAMES, stream.writes # byte-for-byte, no re-framing
    assert stream.closed?
    assert_predicate upstream, :finished?
    assert_equal 9123, factory_opts.fetch(0)[:port]
    assert_equal 5, factory_opts.fetch(0)[:open_timeout]
    assert_equal 60, factory_opts.fetch(0)[:read_timeout]
    req = upstream.requests.fetch(0)
    assert_equal '/v1/chat/completions', req.path
    assert_equal '{"model":"muse","stream":true}', req.body
  end

  def test_buffered_relay_strips_hop_headers_and_never_sets_content_length
    forwarder, upstream, factory_opts = build_forwarder(['{"ok":true}'],
                                                         headers: { 'Content-Type' => 'application/json',
                                                                    'Content-Length' => '11',
                                                                    'Connection' => 'keep-alive' })
    status, headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                              method: 'POST', body: '{"model":"muse"}')
    assert_equal 200, status
    assert_equal 'application/json', headers['content-type']
    refute_includes headers.keys, 'content-length'
    refute_includes headers.keys, 'connection'
    assert_equal 'no', headers['x-accel-buffering']
    assert_equal '{"ok":true}', read_body(body)
    assert_equal 600, factory_opts.fetch(0)[:read_timeout]
    assert_equal 5, factory_opts.fetch(0)[:open_timeout]
  end

  def test_buffered_upstream_500_maps_to_single_engine_unavailable_shape
    forwarder, = build_forwarder(['{"detail":"boom"}'], code: '500')
    status, _headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                               method: 'POST', body: '{"model":"muse"}')
    assert_equal 503, status
    assert_equal({ 'error' => 'engine unavailable' }, JSON.parse(read_body(body)))
  end

  def test_client_epipe_closes_upstream_without_raising
    forwarder, upstream, = build_forwarder(FRAMES)
    _, _, body = forwarder.forward(9123, '/metrics/stream', stream: true)
    stream = FakeStream.new(limit: 1, error: Errno::EPIPE)
    body.call(stream) # must not raise (EPIPE recorded as the failed attempt)
    assert_equal FRAMES[0, 2], stream.writes # frame 1 written, EPIPE raised on frame 2's attempt
    assert_predicate upstream, :finished?
    assert stream.closed?
  end
end
