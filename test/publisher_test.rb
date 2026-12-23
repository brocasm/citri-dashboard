# frozen_string_literal: true

require_relative 'test_helper'
require_relative 'sse_test' # FakeStream

# Publisher: Middleware restricted to loopback peers on the two metrics routes
# (Phase 2, 02-PLAN §3.2 / W1-T2). No real sockets, no engine process: direct
# #call with explicit REMOTE_ADDR.
class PublisherTest < Minitest::Test
  include Citri::Dashboard

  def setup
    @saved_int = Signal.trap('INT', 'DEFAULT')
    @saved_term = Signal.trap('TERM', 'DEFAULT')
    @engine = FakeEngine.new
    @calls = []
    @publisher = Publisher.new(build_recording_app(@calls), @engine)
  end

  def teardown
    Signal.trap('INT', @saved_int)
    Signal.trap('TERM', @saved_term)
  end

  def env_for(path, method: 'GET', host: '127.0.0.1:8080', remote_addr: '127.0.0.1')
    {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'HTTP_HOST' => host,
      'REMOTE_ADDR' => remote_addr,
      'rack.input' => StringIO.new(''),
      'rack.errors' => StringIO.new
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    out
  end

  def test_metrics_loopback_peer_gets_snapshot_with_exact_top_level_keys
    status, headers, body = @publisher.call(env_for('/metrics'))
    assert_equal 200, status
    payload = JSON.parse(read_body(body))
    assert_equal TOP_LEVEL_KEYS.map(&:to_sym).sort, payload.keys.map(&:to_sym).sort
    assert_equal 'no-store', headers['cache-control']
  end

  def test_non_loopback_peer_gets_403_json_no_store_on_metrics
    status, headers, body = @publisher.call(env_for('/metrics', remote_addr: '192.168.1.20'))
    assert_equal 403, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
    assert_equal 'no-store', headers['cache-control']
    assert_equal({ 'error' => 'loopback access only' }, JSON.parse(read_body(body)))
  end

  def test_non_loopback_peer_gets_403_on_metrics_stream
    status, headers, body = @publisher.call(env_for('/metrics/stream', remote_addr: '192.168.1.20'))
    assert_equal 403, status
    assert_equal 'no-store', headers['cache-control']
    assert_equal({ 'error' => 'loopback access only' }, JSON.parse(read_body(body)))
    # No subscriber was reserved for the rejected stream.
    assert_equal 0, @publisher.recorder.subscriber_count
  end

  def test_ipv6_loopback_peer_gets_200
    status, = @publisher.call(env_for('/metrics', remote_addr: '::1'))
    assert_equal 200, status
  end

  def test_mapped_ipv4_loopback_peer_gets_200
    # E-1: ::ffff:127.0.0.1 (IPv4-mapped) is loopback via .native.
    status, = @publisher.call(env_for('/metrics', remote_addr: '::ffff:127.0.0.1'))
    assert_equal 200, status
  end

  def test_nil_remote_addr_fails_closed_with_403
    status, = @publisher.call(env_for('/metrics', remote_addr: nil))
    assert_equal 403, status
  end

  def test_garbage_remote_addr_fails_closed_with_403
    status, = @publisher.call(env_for('/metrics', remote_addr: 'unknown'))
    assert_equal 403, status
  end

  def test_bad_host_with_loopback_peer_still_gets_host_guard_400
    # The Host guard answers first: 400 text/plain, never the peer 403 JSON.
    status, headers, body = @publisher.call(env_for('/metrics', host: 'evil.example.com', remote_addr: '127.0.0.1'))
    assert_equal 400, status
    assert_equal 'text/plain', headers['content-type']
    assert_match(/loopback Host/, read_body(body))
  end

  def test_monitor_passes_through_to_inner_app_on_engine_port
    [ '/monitor', '/monitor/index.html' ].each do |path|
      status, headers, body = @publisher.call(env_for(path))
      assert_equal 200, status
      assert_equal 'text/plain', headers['content-type'] # inner app's, not static serving
      assert_equal 'inner', read_body(body)
    end
    refute_empty @calls, 'inner app must have received the /monitor requests'
  end

  def test_post_metrics_is_405
    status, headers, = @publisher.call(env_for('/metrics', method: 'POST'))
    assert_equal 405, status
    assert_equal 'GET, HEAD', headers['allow']
  end

  def test_stream_subscriber_is_released_after_close
    status, _, body = @publisher.call(env_for('/metrics/stream'))
    assert_equal 200, status
    assert_equal 1, @publisher.recorder.subscriber_count # slot held; body not run yet

    stream = FakeStream.new(limit: 2) # ends after two successful writes (retry + snapshot)
    body.call(stream)
    assert stream.closed?
    assert_equal 0, @publisher.recorder.subscriber_count
  end

  def test_default_build_root_still_resolves_to_lib_citri_dashboard_build
    # The constant now lives in RackSupport::StaticBuild and is re-exported.
    assert_equal File.expand_path('../lib/citri/dashboard/build', __dir__),
                 Citri::Dashboard::Middleware::DEFAULT_BUILD_ROOT
    assert_equal Citri::Dashboard::RackSupport::StaticBuild::DEFAULT_BUILD_ROOT,
                 Citri::Dashboard::Middleware::DEFAULT_BUILD_ROOT
  end
end