# frozen_string_literal: true

require_relative 'test_helper'

class MiddlewareTest < Minitest::Test
  include Citri::Dashboard

  ID = 'chatcmpl-cccccccccccccccccccccccc'

  def setup
    @engine = FakeEngine.new(model_id: 'MuseGlimmer15/RX7900XTX', context_size: 131072)
    @calls = []
    @inner = build_recording_app(@calls)
    @build_root = Dir.mktmpdir('citri-build')
    FileUtils.mkdir_p(File.join(@build_root, '_app', 'immutable'))
    File.write(File.join(@build_root, 'index.html'), '<!doctype html><title>Citri</title>')
    File.write(File.join(@build_root, '_app', 'immutable', 'app.abc123.js'), 'console.log("citri");')
    File.write(File.join(@build_root, 'favicon.ico'), 'ico-bytes')
    File.write(File.join(@build_root, 'app.mjs'), 'export default 1;')
    File.write(File.join(@build_root, 'manifest.webmanifest'), '{}')
    @outside = Dir.mktmpdir('citri-outside')
    File.write(File.join(@outside, 'secret.txt'), 'TOP-SECRET-OUTSIDE-ROOT')
    @middleware = Middleware.new(@inner, @engine, build_root: @build_root)
  end

  def teardown
    FileUtils.remove_entry(@build_root) if @build_root && File.directory?(@build_root)
    FileUtils.remove_entry(@outside) if @outside && File.directory?(@outside)
  end

  def env_for(path, method: 'GET', host: '127.0.0.1:8080', query: nil)
    {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => query.to_s,
      'HTTP_HOST' => host,
      'rack.input' => StringIO.new(''),
      'rack.errors' => StringIO.new
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    body.close if body.respond_to?(:close)
    out
  end

  # Rack 3: an empty body may be [] or "", both mean no content.
  def empty_body(body)
    assert_equal '', read_body(body)
  end

  def populate(count)
    count.times do |i|
      id = format('chatcmpl-%020d', i)
      @engine.emit(:start, { id: id, prompt_tokens: 100 + i, limit: 64 })
      @engine.emit(:finish, { id: id, finish: 'stop', usage: { prompt_tokens: 100 + i } })
    end
  end

  def test_middleware_registers_one_observer_and_requires_observe
    engine = FakeEngine.new
    Middleware.new(@inner, engine, build_root: @build_root)
    assert_equal 1, engine.observers.size

    assert_raises(ArgumentError) do
      Middleware.new(@inner, FakeEngine.new(observe: false), build_root: @build_root)
    end
  end

  def test_get_metrics_returns_schema_headers_and_engine_envelope
    status, headers, body = @middleware.call(env_for('/metrics'))
    assert_equal 200, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
    assert_equal 'no-store', headers['cache-control']
    assert_equal 'nosniff', headers['x-content-type-options']

    data = JSON.parse(read_body(body))
    assert_equal TOP_LEVEL_KEYS.map(&:to_sym).sort, data.keys.map(&:to_sym).sort
    assert_equal({ 'model' => 'MuseGlimmer15/RX7900XTX', 'max_context' => 131072, 'images' => true },
                 data['engine'])
    live = data['live']
    assert_equal LIVE_KEYS.map(&:to_sym).sort, live.keys.map(&:to_sym).sort
    assert_equal 'idle', live['state']
    assert_equal false, live['busy']
    assert_equal [], data['requests']
    assert_equal 0, data['requests_kept']
    assert_equal TOTALS_KEYS.map(&:to_sym).sort, data['totals'].keys.map(&:to_sym).sort
    assert_equal 0, data['totals']['requests']
    stats = data['stats']
    assert_equal %w[decode_tok_s prompt_tok_s wall_s].sort, stats.keys.sort
    %w[decode_tok_s prompt_tok_s wall_s].each do |key|
      assert_equal STATS_KEYS.map(&:to_sym).sort, stats[key].keys.map(&:to_sym).sort
      assert_equal({ 'mean' => 0.0, 'median' => 0.0, 'p95' => 0.0, 'min' => 0.0, 'max' => 0.0, 'n' => 0 },
                   stats[key])
    end
    assert_kind_of Float, data['time']
  end

  def test_head_metrics_returns_headers_with_empty_body
    status, headers, body = @middleware.call(env_for('/metrics', method: 'HEAD'))
    assert_equal 200, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
    assert_equal 'no-store', headers['cache-control']
    assert_equal 'nosniff', headers['x-content-type-options']
    empty_body(body)
  end

  def test_metrics_rejects_other_methods_without_reading_body
    %w[POST PUT DELETE].each do |method|
      input = StringIO.new('payload')
      env = env_for('/metrics', method: method)
      env['rack.input'] = input
      status, headers, _body = @middleware.call(env)
      assert_equal 405, status
      assert_equal 'GET, HEAD', headers['allow']
      assert_equal 'text/plain', headers['content-type']
      assert_equal 0, input.pos
    end
    assert_empty @calls
  end

  def test_metrics_nested_limit_params_fall_back_to_default_cap
    populate(13)
    ['limit[]=1', 'limit[a]=1'].each do |query|
      status, _headers, body = @middleware.call(env_for('/metrics', query: query))
      assert_equal 200, status
      parsed = JSON.parse(read_body(body))
      assert_equal 12, parsed['requests'].size
      assert_equal 13, parsed['requests_kept']
    end
  end

  def test_metrics_query_params_all_requests_and_limit
    populate(13)

    default = JSON.parse(read_body(@middleware.call(env_for('/metrics'))[2]))
    assert_equal 12, default['requests'].size
    assert_equal 13, default['requests_kept']
    assert_equal format('chatcmpl-%020d', 12), default['requests'][0]['id']

    all = JSON.parse(read_body(@middleware.call(env_for('/metrics', query: 'all_requests=true'))[2]))
    assert_equal 13, all['requests'].size
    assert_equal 13, all['requests_kept']

    limited = JSON.parse(read_body(@middleware.call(env_for('/metrics', query: 'limit=2'))[2]))
    assert_equal 2, limited['requests'].size
    assert_equal 13, limited['requests_kept']

    %w[limit=0 limit=-1 limit=bogus].each do |query|
      parsed = JSON.parse(read_body(@middleware.call(env_for('/metrics', query: query))[2]))
      assert_equal 12, parsed['requests'].size
      assert_equal 13, parsed['requests_kept']
    end
  end

  def test_exact_route_matching_and_passthrough
    ['/metricsX', '/metrics/', '/monitorX', '/health', '/v1/chat/completions'].each do |path|
      env = env_for(path, host: 'example.org')
      status, headers, body = @middleware.call(env)
      assert_equal 200, status
      assert_equal 'text/plain', headers['content-type']
      assert_equal 'inner', read_body(body)
      assert_equal 0, env['rack.input'].pos
    end
    assert_equal 5, @calls.size
    assert_equal '/metricsX', @calls[0]['PATH_INFO']
    assert_equal '/v1/chat/completions', @calls[4]['PATH_INFO']
  end

  def test_loopback_host_check
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      assert_equal 400, @middleware.call(env_for(path, host: 'example.org'))[0]
      assert_equal 400, @middleware.call(env_for(path, host: nil))[0]
      assert_equal 400, @middleware.call(env_for(path, host: '127.0.0.1:0'))[0]
      assert_equal 400, @middleware.call(env_for(path, host: '127.0.0.1:99999'))[0]
    end

    ['localhost', '127.0.0.1:8080', '[::1]:8080'].each do |host|
      assert_equal 200, @middleware.call(env_for('/metrics', host: host))[0]
    end
  end

  def test_monitor_serves_static_build
    status, headers, body = @middleware.call(env_for('/monitor'))
    assert_equal 200, status
    assert_equal 'text/html; charset=utf-8', headers['content-type']
    assert_equal 'no-cache', headers['cache-control']
    assert_equal 'nosniff', headers['x-content-type-options']
    assert_includes read_body(body), '<!doctype html>'

    status, headers, _body = @middleware.call(env_for('/monitor/'))
    assert_equal 200, status
    assert_equal 'no-cache', headers['cache-control']

    status, headers, body = @middleware.call(env_for('/monitor/_app/immutable/app.abc123.js'))
    assert_equal 200, status
    assert_equal 'public, max-age=31536000, immutable', headers['cache-control']
    assert_includes read_body(body), 'console.log'

    status, headers, _body = @middleware.call(env_for('/monitor/favicon.ico'))
    assert_equal 200, status
    assert_equal 'no-cache', headers['cache-control']

    status, headers, body = @middleware.call(env_for('/monitor/app.mjs'))
    assert_equal 200, status
    assert_equal 'application/javascript', headers['content-type']

    status, headers, _body = @middleware.call(env_for('/monitor/manifest.webmanifest'))
    assert_equal 200, status
    assert_equal 'application/manifest+json', headers['content-type']

    status, _headers, body = @middleware.call(env_for('/monitor', method: 'HEAD'))
    assert_equal 200, status
    empty_body(body)

    assert_equal 404, @middleware.call(env_for('/monitor/nope.js'))[0]

    status, headers, _body = @middleware.call(env_for('/monitor', method: 'POST'))
    assert_equal 405, status
    assert_equal 'GET, HEAD, OPTIONS', headers['allow']
  end

  def test_monitor_options_request_does_not_crash
    status, _headers, _body = @middleware.call(env_for('/monitor/index.html', method: 'OPTIONS'))
    refute_equal 500, status
  end

  def test_monitor_rejects_traversal_and_dot_segments
    [
      '/monitor/../secret.txt',
      '/monitor/%2e%2e/secret.txt',
      '/monitor/.hidden',
      '/monitor/_app/../../secret.txt'
    ].each do |path|
      status, _headers, body = @middleware.call(env_for(path))
      assert_equal 404, status
      refute_includes read_body(body), 'TOP-SECRET-OUTSIDE-ROOT'
    end

    assert_equal 200, @middleware.call(env_for('/monitor/_app/immutable/app.abc123.js'))[0]
  end

  def test_monitor_symlink_escaping_build_root_returns_404
    File.symlink(@outside, File.join(@build_root, 'escape'))
    status, _headers, body = @middleware.call(env_for('/monitor/escape/secret.txt'))
    assert_equal 404, status
    refute_includes read_body(body), 'TOP-SECRET-OUTSIDE-ROOT'
    # Normal serving inside the build root still works after the guard.
    assert_equal 200, @middleware.call(env_for('/monitor/index.html'))[0]
  end

  def test_monitor_null_byte_paths_never_raise
    # Audit F8: decoded null bytes must not reach File.realpath unguarded.
    ['/monitor/%00', '/monitor/sub%00.txt', '/monitor/x%00y'].each do |path|
      status, _headers, body = @middleware.call(env_for(path))
      assert_includes [400, 404], status, "null-byte path #{path} raised (status #{status})"
      refute_includes read_body(body), 'TOP-SECRET-OUTSIDE-ROOT'
    end
  end

  def test_middleware_observer_failure_does_not_break_requests
    poison = Hash.new { |_hash, _key| raise 'boom' }
    quiet do
      @engine.emit(:start, poison)
    end

    status, _headers, body = @middleware.call(env_for('/metrics'))
    assert_equal 200, status
    data = JSON.parse(read_body(body))
    assert_equal TOP_LEVEL_KEYS.map(&:to_sym).sort, data.keys.map(&:to_sym).sort
  end

  def test_metrics_json_contains_no_prompt_content_or_unknown_keys
    @engine.emit(:start, { id: ID, prompt_tokens: 500, limit: 32,
                           prompt: 'SECRET-PROMPT-CONTENT', system: 'top-secret' })
    @engine.emit(:progress, { id: ID, processed: 250, total: 500, content: 'SECRET-GENERATED' })
    @engine.emit(:finish, { id: ID, finish: 'stop',
                            usage: { prompt_tokens: 500, prompt_tokens_details: { cached_tokens: 0 } },
                            timings: { prompt_ms: 100.0, predicted_ms: 50.0, predicted_n: 10 },
                            content: 'SECRET-GENERATED', error: nil })

    raw = read_body(@middleware.call(env_for('/metrics'))[2])
    refute_includes raw, 'SECRET'
    data = JSON.parse(raw)
    entry = data['requests'][0]
    assert_equal ENTRY_KEYS.map(&:to_sym).sort, entry.keys.map(&:to_sym).sort
    assert_equal 500, entry['prompt_tokens']
    assert_nil entry['error_class']
  end
  def test_default_build_root_is_lib_citri_dashboard_build
    expected = File.expand_path('../lib/citri/dashboard/build', __dir__) # lib/citri/dashboard/build
    assert_equal expected, Citri::Dashboard::Middleware::DEFAULT_BUILD_ROOT
    # Serve the real committed build read-only; never mutate repo files here.
    index = File.join(expected, 'index.html')
    committed = File.binread(index)
    mw = Middleware.new(@inner, @engine)
    status, headers, body = mw.call(env_for('/monitor'))
    assert_equal 200, status
    assert_match %r{text/html}, headers['content-type'].to_s
    assert_equal committed, read_body(body)
    # No file writes/deletes: the committed index.html is byte-identical after serving.
    assert_equal committed, File.binread(index)
  end

  def test_allowed_host_accepts_configured_ip_and_loopback
    mw = Middleware.new(@inner, @engine, allowed_host: '100.144.33.185', build_root: @build_root)
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      ['100.144.33.185', '100.144.33.185:8787', '127.0.0.1:8787', 'localhost'].each do |host|
        assert_equal 200, mw.call(env_for(path, host: host))[0], "#{path} with Host #{host}"
      end
    end
  end

  def test_allowed_host_rejects_everything_else
    mw = Middleware.new(@inner, @engine, allowed_host: '100.144.33.185', build_root: @build_root)
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      ['evil.example', '100.144.33.186', '100.144.33.185.evil.example',
       '100.144.33.185:0', '100.144.33.185:99999', nil].each do |host|
        assert_equal 400, mw.call(env_for(path, host: host))[0], "#{path} with Host #{host.inspect}"
      end
    end
  end

  def test_default_middleware_still_rejects_non_loopback_host
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      assert_equal 400, @middleware.call(env_for(path, host: '100.144.33.185:8787'))[0]
    end
  end

  def test_allowed_host_supports_ipv6
    mw = Middleware.new(@inner, @engine, allowed_host: 'fd00::1', build_root: @build_root)
    assert_equal 200, mw.call(env_for('/metrics', host: 'fd00::1'))[0]
    assert_equal 200, mw.call(env_for('/metrics', host: '[fd00::1]:8787'))[0]
    assert_equal 400, mw.call(env_for('/metrics', host: '[fd00::2]:8787'))[0]
  end

  def test_allowed_host_rejects_invalid_values_early
    ['0.0.0.0', '::', '*', '100.144.33.185:8787', ''].each do |value|
      assert_raises(ArgumentError) do
        Middleware.new(@inner, @engine, allowed_host: value, build_root: @build_root)
      end
    end
  end

  def test_allowed_host_accepts_bare_fqdn
    mw = Middleware.new(@inner, @engine, allowed_host: 'cachyos-ia.netbird.grevire', build_root: @build_root)
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      ['cachyos-ia.netbird.grevire', 'cachyos-ia.netbird.grevire:8787',
       'CACHYOS-IA.NETBIRD.GREVIRE:8787'].each do |host|
        assert_equal 200, mw.call(env_for(path, host: host))[0], "#{path} with Host #{host}"
      end
    end
  end

  def test_allowed_host_accepts_comma_separated_ip_and_fqdn
    mw = Middleware.new(@inner, @engine,
                        allowed_host: '100.144.33.185,cachyos-ia.netbird.grevire',
                        build_root: @build_root)
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      ['100.144.33.185', '100.144.33.185:8787', 'cachyos-ia.netbird.grevire',
       'cachyos-ia.netbird.grevire:8787', 'CACHYOS-IA.NETBIRD.GREVIRE:8787',
       '127.0.0.1:8787', 'localhost'].each do |host|
        assert_equal 200, mw.call(env_for(path, host: host))[0], "#{path} with Host #{host}"
      end
    end
  end

  def test_allowed_host_fqdn_list_rejects_lookalikes_and_bad_ports
    mw = Middleware.new(@inner, @engine,
                        allowed_host: '100.144.33.185,cachyos-ia.netbird.grevire',
                        build_root: @build_root)
    ['/metrics', '/metrics/stream', '/monitor/'].each do |path|
      ['evil.example', '100.144.33.185.evil.example', 'cachyos-ia.netbird.grevire.evil.example',
       '100.144.33.005', 'cachyos-ia.netbird.grevire:0', 'cachyos-ia.netbird.grevire:99999',
       'cachyos-ia.netbird.grevire ', ' user@cachyos-ia.netbird.grevire', ':0', ':99999', nil].each do |host|
        assert_equal 400, mw.call(env_for(path, host: host))[0], "#{path} with Host #{host.inspect}"
      end
    end
  end

  def test_allowed_host_rejects_malformed_lists
    ['*', '*.netbird.grevire', 'cachyos-ia.netbird.grevire:8787', '0.0.0.0', '::',
     '100.144.33.185/24', '100.144.33.185,', ',cachyos-ia.netbird.grevire', '',
     'http://cachyos-ia.netbird.grevire', 'host name', 'cache_host.netbird.grevire',
     'cachyos-ia.netbird.grevire.',
     '100.144.33.185,,cachyos-ia.netbird.grevire'].each do |value|
      assert_raises(ArgumentError, "allowed_host #{value.inspect} should be rejected") do
        Middleware.new(@inner, @engine, allowed_host: value, build_root: @build_root)
      end
    end
  end
end
