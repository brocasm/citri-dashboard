# frozen_string_literal: true

require_relative 'test_helper'
require_relative 'sse_test' # FakeStream

# Proxy: dashboard-side app forwarding /metrics + /metrics/stream to the
# engine publisher and serving /monitor* from the committed build
# (Phase 2, 02-PLAN §3.3 / W2-T1). No real sockets: `http_factory` is injected.
class ProxyTest < Minitest::Test
  include Citri::Dashboard

  BUILD_ROOT = File.expand_path('../lib/citri/dashboard/build', __dir__)

  # Upstream response stand-in: headers + body + chunked read_body.
  class FakeResponse
    attr_reader :code

    def initialize(code, headers, body)
      @code = code
      @headers = headers
      @body = body
    end

    def each_header
      @headers.each { |name, value| yield name, value }
    end

    def body
      @body
    end

    def read_body
      yield @body
      ''
    end
  end

  # Net::HTTP stand-in. The handler either returns a FakeResponse or raises.
  class FakeHttp
    attr_reader :requests

    def initialize(&handler)
      @handler = handler
      @requests = []
      @started = false
      @finished = false
    end

    def request(req, &block)
      @requests << req
      @started = true
      response = @handler.call(req)
      block&.call(response)
      response
    end

    def started?
      @started
    end

    def finish
      @finished = true
    end

    def finished?
      @finished
    end
  end

  def setup
    @saved_int = Signal.trap('INT', 'DEFAULT')
    @saved_term = Signal.trap('TERM', 'DEFAULT')
  end

  def teardown
    # Signal.trap('DEFAULT') returns nil; restoring nil would raise, so only
    # restore callable/known handlers.
    Signal.trap('INT', @saved_int) unless @saved_int.nil?
    Signal.trap('TERM', @saved_term) unless @saved_term.nil?
    Array(@token_files).each { |path| File.unlink(path) if File.file?(path) }
  end

  def build_proxy(handler, **opts)
    factory = lambda { |_host, _port|
      http = FakeHttp.new(&handler)
      @last_http = http
      http
    }
    Proxy.new(publisher_url: 'http://127.0.0.1:8080', build_root: BUILD_ROOT,
              http_factory: factory, **opts)
  end

  def env_for(path, method: 'GET', host: '127.0.0.1:8082', query: '')
    {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => query,
      'HTTP_HOST' => host,
      'REMOTE_ADDR' => '127.0.0.1',
      'rack.input' => StringIO.new(''),
      'rack.errors' => StringIO.new
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    out
  end

  # --- /monitor via StaticBuild (mirrors dashboard_build_test) ---

  def test_monitor_serves_index_with_200
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for /monitor' })
    res = Rack::MockRequest.new(proxy).get('/monitor', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_includes res['content-type'], 'text/html'
    assert_includes res.body, 'Citri Monitor'
  end

  def test_monitor_immutable_assets_get_immutable_cache_control
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for assets' })
    asset = Dir.glob(File.join(BUILD_ROOT, '_app/immutable/**/*')).find { |f| File.file?(f) }
    rel = asset.delete_prefix(BUILD_ROOT)
    res = Rack::MockRequest.new(proxy).get("/monitor#{rel}", 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_equal 'public, max-age=31536000, immutable', res['cache-control']
    assert_equal 'nosniff', res['x-content-type-options']
  end

  def test_monitor_traversal_is_rejected
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for traversal' })
    mock = Rack::MockRequest.new(proxy)
    assert_equal 404, mock.get('/monitor/../Gemfile', 'HTTP_HOST' => '127.0.0.1:8082').status
    assert_equal 404, mock.get('/monitor/..%2FGemfile', 'HTTP_HOST' => '127.0.0.1:8082').status
    assert_equal 404, mock.get('/monitor/%2e%2e/Gemfile', 'HTTP_HOST' => '127.0.0.1:8082').status
  end

  def test_bad_host_gets_host_guard_400_on_every_route
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for bad Host' })
    %w[/monitor /metrics /metrics/stream /nope].each do |path|
      status, headers, body = proxy.call(env_for(path, host: 'evil.example.com'))
      assert_equal 400, status, path
      assert_equal 'text/plain', headers['content-type']
      assert_match(/loopback Host/, read_body(body))
    end
  end

  # --- /metrics forwarding ---

  def test_metrics_relays_200_and_forwards_query_string
    proxy = build_proxy(->(_) { FakeResponse.new('200', { 'content-type' => 'application/json' }, '{"ok":true}') })
    status, headers, body = proxy.call(env_for('/metrics', query: 'limit=100'))
    assert_equal 200, status
    assert_equal '{"ok":true}', read_body(body)
    assert_equal 'application/json', headers['content-type']
    assert_equal 'no-store', headers['cache-control']
    assert_equal 'nosniff', headers['x-content-type-options']
    assert_equal '/metrics?limit=100', @last_http.requests.first.path
  end

  def test_head_metrics_relays_without_body
    proxy = build_proxy(->(_) { FakeResponse.new('200', {}, '{"ok":true}') })
    status, _, body = proxy.call(env_for('/metrics', method: 'HEAD'))
    assert_equal 200, status
    assert_equal [], body
  end

  def test_upstream_connection_errors_become_503_engine_unavailable
    [Errno::ECONNREFUSED, Net::ReadTimeout].each do |error|
      proxy = build_proxy(->(_) { raise error })
      status, headers, body = proxy.call(env_for('/metrics'))
      assert_equal 503, status
      assert_equal 'no-store', headers['cache-control']
      assert_equal({ 'error' => 'engine unavailable' }, JSON.parse(read_body(body)))
    end
  end

  def test_upstream_500_is_relayed_as_503_json_never_raw_body
    proxy = build_proxy(->(_) { FakeResponse.new('500', {}, 'engine internal boom') })
    status, headers, body = proxy.call(env_for('/metrics'))
    assert_equal 503, status
    assert_equal 'no-store', headers['cache-control']
    assert_equal({ 'error' => 'engine unavailable' }, JSON.parse(read_body(body)))
  end

  def test_hop_by_hop_and_date_server_headers_are_stripped
    proxy = build_proxy(->(_) do
      FakeResponse.new('200',
                       { 'content-type' => 'application/json',
                         'content-length' => '11',
                         'transfer-encoding' => 'chunked',
                         'connection' => 'keep-alive',
                         'date' => 'Wed, 01 Jan 2025 00:00:00 GMT',
                         'server' => 'webrick' },
                       '{"ok":true}')
    end)
    _, headers, = proxy.call(env_for('/metrics'))
    %w[content-length transfer-encoding connection keep-alive date server].each do |name|
      refute_includes headers.keys, name
    end
    # Relay keeps the upstream content-type verbatim; only cache-control and
    # nosniff are (re)set by the proxy.
    assert_equal 'application/json', headers['content-type']
  end

  def test_post_metrics_is_405
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for POST' })
    status, headers, = proxy.call(env_for('/metrics', method: 'POST'))
    assert_equal 405, status
    assert_equal 'GET, HEAD', headers['allow']
  end

  # --- /metrics/stream SSE relay ---

  def test_stream_returns_200_sse_headers_and_callable_body
    proxy = build_proxy(->(_) { FakeResponse.new('200', {}, '') })
    status, headers, body = proxy.call(env_for('/metrics/stream'))
    assert_equal 200, status
    assert_equal 'text/event-stream', headers['content-type']
    assert_equal 'no-cache', headers['cache-control']
    assert_equal 'no', headers['x-accel-buffering']
    assert_equal 'nosniff', headers['x-content-type-options']
    refute_includes headers.keys, 'content-length'
    assert body.respond_to?(:call)
    refute body.respond_to?(:each), 'stream body must not be enumerable'
  end

  def test_stream_body_relays_chunks_with_per_chunk_flush
    proxy = build_proxy(->(req) do
      assert_equal '/metrics/stream', req.path
      FakeResponse.new('200', {}, "retry: 2000\n\nevent: snapshot\n\n")
    end)
    _, _, body = proxy.call(env_for('/metrics/stream'))
    stream = FakeStream.new
    body.call(stream)
    assert_equal ["retry: 2000\n\nevent: snapshot\n\n"], stream.writes
    assert_equal 1, stream.flushes # flushed once per chunk
    assert stream.closed?
    assert_predicate @last_http, :finished? # ensure ran: session finished
  end

  def test_stream_upstream_failure_inside_body_closes_without_raising
    proxy = build_proxy(->(_) { raise Errno::ECONNREFUSED })
    _, _, body = proxy.call(env_for('/metrics/stream'))
    stream = FakeStream.new
    body.call(stream) # must not raise
    assert_empty stream.writes # write nothing: EventSource retries
    assert stream.closed?
  end

  def test_stream_post_is_405
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for POST' })
    status, headers, = proxy.call(env_for('/metrics/stream', method: 'POST'))
    assert_equal 405, status
    assert_equal 'GET', headers['allow']
  end

  # --- /control routes (02-PLAN §3.5, W4-T1) ---

  # Fake daemon socket: captures the request line, replies with one canned line.
  class FakeSocket
    attr_reader :writes, :closed

    def initialize(reply_line: nil)
      @reply_line = reply_line
      @writes = []
      @closed = false
    end

    def write(data)
      @writes << data
      data.bytesize
    end

    def wait_readable(_timeout = nil)
      !@reply_line.nil?
    end

    def readpartial(_len = nil)
      line = @reply_line
      @reply_line = nil
      line
    end

    def close
      @closed = true
    end
  end

  STATUS_BODY = JSON.generate({
    'ok' => true, 'action' => 'status', 'busy' => false,
    'backends' => [
      { 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true },
      { 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'inactive', 'active' => false }
    ],
    'recent' => []
  })
  TOKEN = 's3cr3t-tok3n'

  def write_token
    path = File.join(Dir.tmpdir, "citri-proxy-test-token-#{Process.pid}-#{SecureRandom.hex(4)}")
    File.write(path, "#{TOKEN}\n")
    (@token_files ||= []) << path
    @token_file = path
  end

  def build_control_proxy(reply_line:, probe_result: true, socket_path: '/run/fake-control.sock')
    write_token
    socket = FakeSocket.new(reply_line: reply_line)
    proxy = Proxy.new(publisher_url: 'http://127.0.0.1:8080', build_root: BUILD_ROOT,
                      http_factory: ->(_h, _p) { flunk 'no upstream call expected' },
                      socket_factory: ->(_path) { socket },
                      probe: ->(_host, _port) { probe_result },
                      control_socket: socket_path, token_file: @token_file)
    [proxy, socket]
  end

  def control_env_with_body(path, body, content_type: 'application/json', origin: nil)
    env = env_for(path, method: 'POST', host: '127.0.0.1:8082')
    env['CONTENT_TYPE'] = content_type
    env['HTTP_ORIGIN'] = origin if origin
    env['rack.input'] = StringIO.new(body)
    env
  end

  def test_status_relays_daemon_line_plus_publisher_reachable
    proxy, socket = build_control_proxy(reply_line: "#{STATUS_BODY}\n", probe_result: true)
    status, headers, body = proxy.call(env_for('/control/status'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal true, parsed['ok']
    assert_equal true, parsed['publisher_reachable']
    assert_equal 'no-store', headers['cache-control']
    # Request carried action + token from the token file.
    request = JSON.parse(socket.writes.first.chomp)
    assert_equal 'status', request['action']
    assert_equal TOKEN, request['token']
  end

  def test_status_reaches_publisher_unreachable_flag
    proxy, = build_control_proxy(reply_line: "#{STATUS_BODY}\n", probe_result: false)
    status, _, body = proxy.call(env_for('/control/status'))
    assert_equal 200, status
    assert_equal false, JSON.parse(read_body(body))['publisher_reachable']
  end

  def test_status_missing_socket_is_503_daemon_unavailable
    proxy = Proxy.new(publisher_url: 'http://127.0.0.1:8080', build_root: BUILD_ROOT,
                      http_factory: ->(_h, _p) { flunk 'no upstream call expected' },
                      socket_factory: ->(_path) { raise Errno::ENOENT },
                      probe: ->(_h, _p) { true },
                      control_socket: '/run/fake-control.sock', token_file: nil)
    status, _, body = proxy.call(env_for('/control/status'))
    assert_equal 503, status
    assert_equal({ 'error' => 'control daemon unavailable' }, JSON.parse(read_body(body)))
  end

  def test_control_status_only_accepts_get
    proxy, = build_control_proxy(reply_line: nil)
    status, headers, = proxy.call(env_for('/control/status', method: 'POST'))
    assert_equal 405, status
    assert_equal 'GET', headers['allow']
  end

  def test_control_action_rejects_get_with_405_allow_post
    proxy, = build_control_proxy(reply_line: nil)
    status, headers, = proxy.call(env_for('/control/action', method: 'GET'))
    assert_equal 405, status
    assert_equal 'POST', headers['allow']
  end

  def test_control_action_requires_json_content_type
    proxy, = build_control_proxy(reply_line: nil)
    status, headers, = proxy.call(control_env_with_body('/control/action', '{"action":"start"}',
                                                        content_type: 'text/plain'))
    assert_equal 415, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
  end

  def test_control_action_rejects_oversized_body_with_413
    proxy, = build_control_proxy(reply_line: nil)
    status, _, = proxy.call(control_env_with_body('/control/action', 'x' * 2048))
    assert_equal 413, status
  end

  def test_control_action_rejects_non_object_json_with_400
    proxy, = build_control_proxy(reply_line: nil)
    status, _, = proxy.call(control_env_with_body('/control/action', '[1,2]'))
    assert_equal 400, status
    status, _, = proxy.call(control_env_with_body('/control/action', 'not json'))
    assert_equal 400, status
  end

  def test_control_action_origin_guard
    proxy, = build_control_proxy(reply_line: JSON.generate('ok' => true) + "\n")
    status, _, = proxy.call(control_env_with_body('/control/action', '{"action":"start"}',
                                                  origin: 'https://evil.example'))
    assert_equal 403, status

    status, _, body = proxy.call(control_env_with_body('/control/action', '{"action":"start"}',
                                                       origin: 'http://127.0.0.1:8082'))
    assert_equal 200, status
    assert_equal true, JSON.parse(read_body(body))['ok']
  end

  def test_control_action_maps_bad_token_to_503_without_echoing_token
    proxy, socket = build_control_proxy(reply_line: JSON.generate('ok' => false, 'code' => 'bad_token') + "\n")
    status, _, body = proxy.call(control_env_with_body('/control/action', '{"action":"start","backend":"qwen4"}'))
    assert_equal 503, status
    refute_includes read_body(body), TOKEN
    # The token went to the daemon over the socket, not into the response.
    assert_equal TOKEN, JSON.parse(socket.writes.first.chomp)['token']
  end

  def test_control_action_maps_busy_to_409
    proxy, = build_control_proxy(reply_line: JSON.generate('ok' => false, 'code' => 'busy') + "\n")
    status, _, body = proxy.call(control_env_with_body('/control/action', '{"action":"start","backend":"qwen4"}'))
    assert_equal 409, status
    assert_equal 'busy', JSON.parse(read_body(body))['code']
  end

  def test_control_action_maps_timeout_to_504
    proxy, = build_control_proxy(reply_line: JSON.generate('ok' => false, 'code' => 'timeout') + "\n")
    status, _, = proxy.call(control_env_with_body('/control/action', '{"action":"start","backend":"qwen4"}'))
    assert_equal 504, status
  end

  def test_control_action_maps_invalid_backend_to_400_preserving_code
    proxy, = build_control_proxy(reply_line: JSON.generate('ok' => false, 'code' => 'invalid_backend') + "\n")
    status, _, body = proxy.call(control_env_with_body('/control/action', '{"action":"start","backend":"nope"}'))
    assert_equal 400, status
    assert_equal 'invalid_backend', JSON.parse(read_body(body))['code']
  end

  def test_control_action_maps_other_failures_to_502
    proxy, = build_control_proxy(reply_line: JSON.generate('ok' => false, 'code' => 'stop_failed', 'error' => 'boom') + "\n")
    status, _, body = proxy.call(control_env_with_body('/control/action', '{"action":"stop","backend":"qwen4","confirm":true}'))
    assert_equal 502, status
    assert_equal 'stop_failed', JSON.parse(read_body(body))['code']
  end

  def test_control_token_never_appears_in_any_response_body
    replies = [
      "#{STATUS_BODY}\n",
      JSON.generate('ok' => false, 'code' => 'bad_token') + "\n",
      JSON.generate('ok' => true, 'action' => 'start') + "\n"
    ]
    replies.each do |reply_line|
      # Fresh socket per route so the status call cannot consume the action reply.
      status_proxy, status_socket = build_control_proxy(reply_line: reply_line)
      action_proxy, action_socket = build_control_proxy(reply_line: reply_line)

      status, _headers, body = status_proxy.call(env_for('/control/status'))
      refute_includes read_body(body), TOKEN
      assert_equal TOKEN, JSON.parse(status_socket.writes.first.chomp)['token']

      _status2, headers2, body2 = action_proxy.call(
        control_env_with_body('/control/action', '{"action":"start","backend":"qwen4","confirm":true}')
      )
      refute_includes read_body(body2), TOKEN
      headers2.each_value { |v| refute_includes v.to_s, TOKEN }
      assert_equal TOKEN, JSON.parse(action_socket.writes.first.chomp)['token']
    end
  end

  # --- catch-all + URL validation ---

  def test_unknown_path_is_404_json
    proxy = build_proxy(->(_) { flunk 'no upstream call expected for unknown path' })
    status, headers, body = proxy.call(env_for('/nope'))
    assert_equal 404, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
    assert_equal({ 'error' => 'not found' }, JSON.parse(read_body(body)))
  end

  def test_bad_publisher_url_raises_argument_error_naming_env_var
    ['not a url', 'ftp://127.0.0.1:8080', 'http://'].each do |url|
      error = assert_raises(ArgumentError) do
        Proxy.new(publisher_url: url, http_factory: ->(_, _) { flunk 'factory unused' })
      end
      assert_includes error.message, 'CITRI_PUBLISHER_URL'
    end
  end
end
