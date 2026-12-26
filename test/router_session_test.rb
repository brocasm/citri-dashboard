# frozen_string_literal: true

require 'test_helper'
require 'citri/router'
require_relative 'sse_test' # FakeStream

# W2-T3: Citri::Router::Session — Bearer on every route, dashboard cookie for
# EventSource/same-origin fetch. Env hashes + server.call (router_test pattern),
# injectable clock.
class RouterSessionTest < Minitest::Test
  TOKEN = 'tok-aaaa-1234'
  OTHER_TOKEN = 'tok-bbbb-5678'
  CATALOG = { 'muse' => { ru: 'examples/config_muse.ru', models: ['muse'] } }.freeze

  # Supervisor stand-in: backend => entry, mounted = first ready.
  class FakeSupervisor
    def initialize(engines = {})
      @engines = engines
    end

    def status(backend)
      entry = @engines[backend]
      entry&.dup
    end

    def mounted
      @engines.find { |_name, entry| entry[:state] == 'ready' }
    end
  end

  # Forwarder stand-in: records upstream calls.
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

  # Engine stand-in: canned SSE frames (router_test pattern).
  class FakeUpstream
    attr_reader :requests

    def initialize(frames, code: '200', headers: {})
      @frames = frames
      @code = code
      @headers = headers
      @requests = []
    end

    def request(req)
      @requests << req
      reply = FakeReply.new(@code, @headers, @frames)
      yield reply if block_given? # Net::HTTP yields the response to the block
      reply
    end

    def finish; end

    class FakeReply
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
  end

  def build_server(token: TOKEN, **opts)
    supervisor = opts.delete(:supervisor) || FakeSupervisor.new
    forwarder = opts.delete(:forwarder) || FakeForwarder.new
    dashboard = opts.delete(:dashboard) || ->(_env) { [200, { 'content-type' => 'text/html' }, ['<html>monitor</html>']] }
    build_root = opts.delete(:build_root)
    session = if build_root
      Citri::Router::Session.new(token: token, clock: FakeClock.new, build_root: build_root)
    else
      Citri::Router::Session.new(token: token, clock: FakeClock.new)
    end
    Citri::Router::Server.new(catalog: CATALOG, supervisor: supervisor,
                              dashboard: dashboard, forwarder: forwarder,
                              session: session, **opts)
  end

  def call(server, path, method: 'GET', headers: {}, body: '', remote: '127.0.0.1')
    env = {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'HTTP_HOST' => '127.0.0.1:8082',
      'rack.input' => StringIO.new(body),
      'rack.errors' => StringIO.new,
      'REMOTE_ADDR' => remote
    }
    headers.each { |key, value| env[key] = value }
    status, resp_headers, resp_body = server.call(env)
    return [status, resp_headers, ''] if resp_body.is_a?(Proc) # streaming body: test drives it
    out = +''
    resp_body.each { |chunk| out << chunk }
    [status, resp_headers, out]
  end

  def set_cookie(headers)
    Array(headers['set-cookie'])
  end

  def session_cookie(headers)
    cookies = set_cookie(headers)
    refute_empty cookies, 'Set-Cookie expected'
    cookies.find { |c| c.start_with?('citri_session=') }
  end

  def cookie_header(token)
    { 'HTTP_COOKIE' => "citri_session=#{Citri::Router::Session.cookie_value(token)}" }
  end

  # Streaming response: server.call directly (the body is a Proc the test drives).
  def stream_env(headers)
    env = {
      'REQUEST_METHOD' => 'GET',
      'PATH_INFO' => '/metrics/stream',
      'QUERY_STRING' => '',
      'HTTP_HOST' => '127.0.0.1:8082',
      'rack.input' => StringIO.new(''),
      'rack.errors' => StringIO.new,
      'REMOTE_ADDR' => '127.0.0.1'
    }
    headers.each { |key, value| env[key] = value }
    env
  end

  # --- GET /dashboard/login: form, no cookie, no token echoed ---

  def test_login_form_is_html_without_cookie_or_token
    server = build_server
    status, headers, body = call(server, '/dashboard/login')
    assert_equal 200, status
    assert_equal 'text/html; charset=utf-8', headers['content-type']
    assert_empty set_cookie(headers)
    refute_includes body, TOKEN
    assert_match %r{<form[^>]*method="post"}, body
    assert_match %r{<input(?=[^>]*type="password")(?=[^>]*name="token")[^>]*>}, body
    assert_includes body, '<button'
  end

  # HF13: when the committed Svelte build ships a login page, GET
  # /dashboard/login serves it instead of the inline fallback form.
  def test_login_page_serves_the_static_build_when_present
    Dir.mktmpdir('citri-login-build') do |root|
      File.write(File.join(root, 'login.html'),
                 '<!doctype html><html><body><form method="post" action="/dashboard/login">' \
                 '<input type="password" name="token" required>' \
                 '<button type="submit" class="ui-btn">Sign in</button></form></body></html>')
      server = build_server(build_root: root)
      status, headers, body = call(server, '/dashboard/login')
      assert_equal 200, status
      assert_equal 'text/html; charset=utf-8', headers['content-type']
      assert_empty set_cookie(headers)
      assert_match('class="ui-btn"', body)
      assert_match('/dashboard/login', body)
      refute_includes body, TOKEN
    end
  end

  def test_login_page_falls_back_to_inline_form_without_build
    Dir.mktmpdir('citri-login-empty') do |root|
      server = build_server(build_root: root)
      status, headers, body = call(server, '/dashboard/login')
      assert_equal 200, status
      assert_equal 'text/html; charset=utf-8', headers['content-type']
      assert_includes body, '<form method="post">'
      assert_includes body, '<input type="password" name="token">'
    end
  end

  # --- POST /dashboard/login: bearer in the Authorization header ---

  def test_login_with_bearer_sets_session_cookie
    server = build_server
    status, headers, = call(server, '/dashboard/login', method: 'POST',
                            headers: { 'HTTP_AUTHORIZATION' => "Bearer #{TOKEN}" })
    assert_equal 302, status
    assert_equal '/monitor', headers['location']
    cookie = session_cookie(headers)
    value = cookie.split(';').first.sub('citri_session=', '')
    assert_match(/\A[0-9a-f]{64}\z/, value)
    refute_equal TOKEN, value
    assert_includes cookie, 'Path=/'
    assert_includes cookie, 'HttpOnly'
    assert_includes cookie, 'SameSite=Strict'
    assert_includes cookie, 'Max-Age=86400'
  end

  def test_login_with_token_form_field_behaves_identically
    server = build_server
    status, headers, = call(server, '/dashboard/login', method: 'POST',
                            headers: { 'CONTENT_TYPE' => 'application/x-www-form-urlencoded' },
                            body: "token=#{TOKEN}")
    assert_equal 302, status
    assert_equal '/monitor', headers['location']
    assert_includes session_cookie(headers), 'Max-Age=86400'
  end

  def test_wrong_token_login_is_401_without_cookie
    server = build_server
    status, headers, body = call(server, '/dashboard/login', method: 'POST',
                                 headers: { 'CONTENT_TYPE' => 'application/x-www-form-urlencoded' },
                                 body: 'token=nope')
    assert_equal 401, status
    assert_empty set_cookie(headers)
  end

  def test_logout_clears_the_cookie
    server = build_server
    status, headers, = call(server, '/dashboard/logout', method: 'POST')
    assert_equal 302, status
    assert_includes session_cookie(headers), 'Max-Age=0'
  end

  # --- protected surfaces ---

  def test_monitor_without_cookie_html_redirects_to_login
    server = build_server
    status, headers, = call(server, '/monitor', headers: { 'HTTP_ACCEPT' => 'text/html' })
    assert_equal 302, status
    assert_equal '/dashboard/login', headers['location']
  end

  def test_monitor_without_cookie_json_is_401
    server = build_server
    status, headers, body = call(server, '/monitor', headers: { 'HTTP_ACCEPT' => 'application/json' })
    assert_equal 401, status
    assert_equal({ 'error' => 'unauthorized', 'code' => 'unauthorized' }, JSON.parse(body))
  end

  def test_monitor_with_valid_cookie_reaches_dashboard
    server = build_server
    status, = call(server, '/monitor', headers: cookie_header(TOKEN))
    assert_equal 200, status
  end

  # --- /metrics/stream: cookie opens the upstream, no cookie does not ---

  def test_metrics_stream_with_cookie_opens_upstream
    upstream = FakeUpstream.new(['data: 1\n\n'])
    factory_opts = []
    factory = lambda { |host, port, open_timeout:, read_timeout:|
      factory_opts << { host: host, port: port }
      upstream
    }
    forwarder = Citri::Router::Forwarder.new(http_factory: factory)
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    env = stream_env(cookie_header(TOKEN))
    status, headers, resp_body = server.call(env)
    assert_equal 200, status
    assert_equal 'text/event-stream', headers['content-type']
    stream = FakeStream.new
    resp_body.call(stream) # drives the relay: this is when the upstream is opened
    assert_equal 9123, factory_opts.fetch(0)[:port]
    assert_includes stream.writes.join, 'data: 1\n\n'
  end

  def test_metrics_stream_without_cookie_is_401_and_no_upstream
    factory_opts = []
    factory = lambda { |host, port, open_timeout:, read_timeout:|
      factory_opts << { host: host, port: port }
      ->(env) { [200, {}, ['']] }
    }
    forwarder = Citri::Router::Forwarder.new(http_factory: factory)
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    status, = call(server, '/metrics/stream')
    assert_equal 401, status
    assert_empty factory_opts, 'no upstream connection without a cookie'
  end

  # --- /control/action CSRF rule (P5-D7) ---

  def test_control_action_with_plain_content_type_is_415
    server = build_server
    status, = call(server, '/control/action', method: 'POST',
                   headers: cookie_header(TOKEN).merge('CONTENT_TYPE' => 'text/plain'),
                   body: '{}')
    assert_equal 415, status
  end

  # W2-T4: /control/* is no longer delegated to the dashboard app — the server
  # answers it from the injected control handler (SupervisorRunner in production).
  def test_control_action_with_json_is_handled_by_the_control_handler
    calls = []
    handler = lambda do |action, backend, _confirm|
      calls << [action, backend]
      { ok: true, action: action, backend: backend }
    end
    server = build_server(server_handler: handler)
    status, = call(server, '/control/action', method: 'POST',
                   headers: cookie_header(TOKEN).merge('CONTENT_TYPE' => 'application/json'),
                   body: '{}')
    assert_equal 200, status
    assert_equal 1, calls.size
  end

  # info-update-release Task C: the update action rides the same auth + CSRF
  # gates as every other /control/action — session cookie or Bearer, JSON body.
  def test_control_update_action_reaches_the_handler_with_session_cookie
    calls = []
    handler = lambda do |action, backend, confirm|
      calls << [action, backend, confirm]
      { ok: true, action: action }
    end
    server = build_server(server_handler: handler)
    status, = call(server, '/control/action', method: 'POST',
                   headers: cookie_header(TOKEN).merge('CONTENT_TYPE' => 'application/json'),
                   body: JSON.generate({ 'action' => 'update', 'confirm' => true }))
    assert_equal 200, status
    assert_equal [['update', nil, true]], calls
  end

  def test_control_update_action_without_cookie_or_bearer_is_401
    calls = []
    handler = lambda do |action, _backend, _confirm|
      calls << [action]
      { ok: true, action: action }
    end
    server = build_server(server_handler: handler)
    status, = call(server, '/control/action', method: 'POST',
                   headers: { 'CONTENT_TYPE' => 'application/json' },
                   body: JSON.generate({ 'action' => 'update', 'confirm' => true }))
    assert_equal 401, status
    assert_empty calls, 'handler must not be reached without auth'
  end

  def test_control_update_action_with_plain_content_type_is_415
    calls = []
    handler = lambda do |action, _backend, _confirm|
      calls << [action]
      { ok: true, action: action }
    end
    server = build_server(server_handler: handler)
    status, = call(server, '/control/action', method: 'POST',
                   headers: cookie_header(TOKEN).merge('CONTENT_TYPE' => 'text/plain'),
                   body: JSON.generate({ 'action' => 'update', 'confirm' => true }))
    assert_equal 415, status
    assert_empty calls
  end

  # --- Bearer header works in place of the cookie on the dashboard surface ---

  def test_bearer_header_works_on_dashboard_surface
    server = build_server
    status, = call(server, '/monitor', headers: { 'HTTP_AUTHORIZATION' => "Bearer #{TOKEN}" })
    assert_equal 200, status
  end

  # --- empty token: every route passes, one warn ---

  def test_empty_token_passes_every_route_with_one_warn
    server = build_server(token: '')
    old_stderr = $stderr
    captured = StringIO.new
    $stderr = captured
    begin
      %w[/monitor /metrics /v1/models /dashboard].each do |path|
        status, = call(server, path)
        refute_equal 401, status, "#{path} must not 401 with an empty token"
      end
    ensure
      $stderr = old_stderr
    end
    assert_equal 1, captured.string.lines.size, 'one warn expected'
  end

  # --- forged / rotated cookies ---

  def test_forged_cookie_is_401
    server = build_server
    status, = call(server, '/monitor', headers: { 'HTTP_COOKIE' => 'citri_session=deadbeef' })
    assert_equal 401, status
  end

  def test_cookie_minted_for_token_a_is_401_once_token_is_b
    server = build_server(token: OTHER_TOKEN)
    status, = call(server, '/monitor', headers: cookie_header(TOKEN))
    assert_equal 401, status
  end

  # --- loopback peer exempt (HostGuard-style peer check) ---

  def test_loopback_peer_is_exempt_on_api_surface
    server = build_server
    status, = call(server, '/v1/models', remote: '127.0.0.1')
    assert_equal 200, status
  end
end
