# frozen_string_literal: true

require_relative 'test_helper'

# Deterministic in-memory SSE stream: records every write attempt, counts
# flushes, raises after the allowed number of successful writes (the failing
# attempt is recorded too), runs an optional hook after each successful write.
# No real HTTP server.
class FakeStream
  attr_reader :writes, :flushes
  attr_writer :on_write

  def initialize(limit: nil, error: IOError, on_write: nil)
    @writes = []
    @flushes = 0
    @limit = limit
    @error = error
    @on_write = on_write
    @closed = false
  end

  def write(data)
    @writes << data
    raise @error if @limit && @writes.size > @limit

    @on_write&.call(data, self)
    data.bytesize
  end

  def flush
    @flushes += 1
  end

  def close
    @closed = true
  end

  def closed?
    @closed
  end
end

class SseTest < Minitest::Test
  include Citri::Dashboard


  ID = 'chatcmpl-dddddddddddddddddddddddd'

  def setup
    # Every SSE subscription installs global INT/TERM traps; isolate and restore
    # them so no trap leaks across tests. Never send a real signal from unit tests.
    @saved_int = Signal.trap('INT', 'DEFAULT')
    @saved_term = Signal.trap('TERM', 'DEFAULT')
    @engine = FakeEngine.new(model_id: 'TestModel', context_size: 4096)
    @calls = []
    @inner = build_recording_app(@calls)
    @middleware = Middleware.new(@inner, @engine)
  end

  def teardown
    Signal.trap('INT', @saved_int)
    Signal.trap('TERM', @saved_term)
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
    out
  end

  def data_frame(snapshot_json)
    "event: snapshot\ndata: #{JSON.generate(snapshot_json)}\n\n"
  end

  def test_stream_headers_and_rack3_callable_body
    status, headers, body = @middleware.call(env_for('/metrics/stream'))
    assert_equal 200, status
    assert_equal 'text/event-stream', headers['content-type']
    assert_equal 'no-cache', headers['cache-control']
    assert_equal 'no', headers['x-accel-buffering']
    assert_equal 'nosniff', headers['x-content-type-options']
    assert_nil headers['content-length']
    assert_respond_to body, :call
    refute_respond_to body, :each
  end

  def test_stream_initial_retry_and_snapshot_frames
    middleware = Middleware.new(@inner, @engine, keepalive_interval: 0.05)
    stream = ::FakeStream.new(limit: 2)
    middleware.call(env_for('/metrics/stream'))[2].call(stream)

    assert_equal "retry: 2000\n\n", stream.writes[0]
    frame = stream.writes[1]
    assert_equal "event: snapshot\n", frame.lines[0]
    assert_equal 1, frame.lines.count { |line| line.start_with?('data: ') } # single-line JSON
    payload = JSON.parse(frame.lines[1].sub('data: ', '').strip)
    assert_equal TOP_LEVEL_KEYS.map(&:to_sym).sort, payload.keys.map(&:to_sym).sort
    assert_equal({ 'model' => 'TestModel', 'max_context' => 4096, 'images' => true }, payload['engine'])
    assert_equal 'idle', payload['live']['state']
    assert_equal [], payload['requests']
    assert_operator stream.flushes, :>=, 2
  end

  def test_stream_emits_changed_snapshot_and_coalesces
    # FakeClock advances 1.0 s on every read, so throttle checks always see
    # time passing; events emitted between two writes coalesce into one frame.
    ticks = 1000.0
    engine = FakeEngine.new(model_id: 'M', context_size: 1024)
    middleware = Middleware.new(@inner, engine,
                                monotonic_clock: -> { ticks += 1.0 }, min_interval: 0.1)
    stream = ::FakeStream.new(limit: 4)
    # Every snapshot write triggers more events; with multiple events emitted
    # between two writes only the latest state must appear in the next frame.
    stream.on_write = lambda do |_data, st|
      next if st.writes.size < 2

      engine.emit(:start, { id: ID, prompt_tokens: 900, limit: 128 })
      engine.emit(:progress, { id: ID, processed: 300, total: 900 })
      engine.emit(:progress, { id: ID, processed: 700, total: 900 })
    end
    # Stale-start `warn` output from re-emitting :start while one is active is expected.
    quiet { middleware.call(env_for('/metrics/stream'))[2].call(stream) }

    assert_equal "retry: 2000\n\n", stream.writes[0]
    first = JSON.parse(stream.writes[1].lines[1].sub('data: ', '').strip)
    assert_equal 'idle', first['live']['state'] # events were emitted after this frame
    snapshots = stream.writes[2..3].map do |frame|
      JSON.parse(frame.lines[1].sub('data: ', '').strip)
    end
    refute_empty snapshots
    snapshots.each do |snapshot|
      assert_equal 'prefill', snapshot['live']['state']
      assert_equal true, snapshot['live']['busy']
      assert_equal 700, snapshot['live']['prompt_processed']
      assert_equal 900, snapshot['live']['prompt_total']
    end
    # 5th write attempt raised, ending the loop.
    assert_equal 5, stream.writes.size
  end

  def test_stream_keepalive_comment_after_idle
    engine = FakeEngine.new
    middleware = Middleware.new(@inner, engine, keepalive_interval: 0.05)
    stream = ::FakeStream.new(limit: 2)

    started = Time.now
    middleware.call(env_for('/metrics/stream'))[2].call(stream)
    elapsed = Time.now - started

    assert_operator elapsed, :<, 2.0
    assert_equal ": keepalive\n\n", stream.writes.last
    assert stream.closed?
    assert_equal 0, middleware.recorder.subscriber_count
  end

  def test_stream_disconnect_cleanup
    engine = FakeEngine.new
    middleware = Middleware.new(@inner, engine)
    stream = ::FakeStream.new(limit: 1, error: Errno::EPIPE)

    middleware.call(env_for('/metrics/stream'))[2].call(stream) # must not raise

    assert_equal "retry: 2000\n\n", stream.writes[0]
    assert stream.closed?
    assert_equal 0, middleware.recorder.subscriber_count
    assert_equal 200, middleware.call(env_for('/metrics/stream'))[0]
  end

  def test_stream_subscriber_cap_returns_503_and_recovers
    engine = FakeEngine.new
    middleware = Middleware.new(@inner, engine, max_subscribers: 1, keepalive_interval: 0.05)

    status, _headers, body = middleware.call(env_for('/metrics/stream'))
    assert_equal 200, status
    assert_equal 1, middleware.recorder.subscriber_count # slot held; body not run yet

    status, headers, body2 = middleware.call(env_for('/metrics/stream'))
    assert_equal 503, status
    assert_equal 'application/json; charset=utf-8', headers['content-type']
    assert_equal 'no-store', headers['cache-control']
    assert_equal({ 'error' => 'too many subscribers' }, JSON.parse(read_body(body2)))

    stream = ::FakeStream.new(limit: 2)
    body.call(stream)
    assert_equal 0, middleware.recorder.subscriber_count
    assert_equal 200, middleware.call(env_for('/metrics/stream'))[0]
  end

  def test_stream_non_get_returns_405
    input = StringIO.new('body-payload')
    env = env_for('/metrics/stream', method: 'POST')
    env['rack.input'] = input
    status, headers, _body = @middleware.call(env)
    assert_equal 405, status
    assert_equal 'GET', headers['allow']
    assert_equal 'text/plain', headers['content-type']
    assert_equal 0, input.pos
    assert_equal 0, @middleware.recorder.subscriber_count
  end

  def test_slow_subscriber_does_not_block_observer
    engine = FakeEngine.new
    middleware = Middleware.new(@inner, engine)
    recorder = middleware.recorder
    gate = Queue.new
    writes = 0

    # write #1 blocks on the gate (slow subscriber); writes #2/#3 fail (the
    # loop keeps running after one failure, like a real SSE server), the
    # 4th ends the body via IOError.
    slow_stream = Object.new
    slow_stream.define_singleton_method(:write) do |_data|
      writes += 1
      next gate.pop if writes == 1
      next raise(IOError, 'stream gone') if writes < 4

      raise(IOError, 'stream gone')
    end
    slow_stream.define_singleton_method(:flush) { nil }
    slow_stream.define_singleton_method(:close) { nil }

    thread = Thread.new { middleware.call(env_for('/metrics/stream'))[2].call(slow_stream) }

    deadline = Time.now + 5
    loop do
      break if recorder.subscriber_count == 1 || Time.now > deadline

      sleep 0.01
    end
    assert_equal 1, recorder.subscriber_count

    snapshot = nil
    finished = Queue.new
    emit_thread = Thread.new do
      engine.emit(:start, { id: ID, prompt_tokens: 100, limit: 64 })
      snapshot = recorder.snapshot
      finished.push(true)
    end
    assert finished.pop(timeout: 2), 'observer/snapshot blocked by slow subscriber'
    assert_equal 'prefill', snapshot[:live][:state]
    assert emit_thread.join(2), 'emit thread hung'

    gate.push(:release)
    thread.join(10)
    refute thread.alive?
    assert_nil thread.value # body exited without raising
    assert_equal 0, recorder.subscriber_count
  end

  def test_body_exits_on_recorder_close
    middleware = Middleware.new(@inner, @engine, keepalive_interval: 15.0)
    stream = ::FakeStream.new
    body = middleware.call(env_for('/metrics/stream'))[2]
    thread = Thread.new { body.call(stream) }

    deadline = Time.now + 2
    loop do
      break if stream.writes.any? || Time.now > deadline

      sleep 0.01
    end
    refute_empty stream.writes, 'body never wrote the initial frame'
    middleware.recorder.close
    assert thread.join(1), 'body did not exit within 1s of close'
    assert_nil thread.value
    assert stream.closed?
    assert_equal 0, middleware.recorder.subscriber_count
  end

  def test_body_exit_is_not_a_keepalive_timeout
    middleware = Middleware.new(@inner, @engine, keepalive_interval: 15.0)
    stream = ::FakeStream.new
    body = middleware.call(env_for('/metrics/stream'))[2]
    thread = Thread.new { body.call(stream) }

    deadline = Time.now + 2
    loop do
      break if stream.writes.any? || Time.now > deadline

      sleep 0.01
    end
    middleware.recorder.close
    assert thread.join(1), 'body did not exit within 1s of close'
    # keepalive is 15s away: exiting at all proves the shutdown flag, not a timeout.
    refute_includes stream.writes, ": keepalive\n\n"
    assert_equal ["retry: 2000\n\n"], stream.writes.reject { |w| w.start_with?('event: snapshot') }
  end

  def test_body_started_after_close_writes_nothing_and_releases_slot
    middleware = Middleware.new(@inner, @engine, keepalive_interval: 15.0)
    body = middleware.call(env_for('/metrics/stream'))[2]
    middleware.recorder.close
    stream = ::FakeStream.new

    thread = Thread.new { body.call(stream) }
    assert thread.join(1), 'post-close body did not exit within 1s'
    assert_nil thread.value
    assert_empty stream.writes
    assert stream.closed?
    assert_equal 0, middleware.recorder.subscriber_count
  end

  def test_stream_request_after_close_returns_503
    middleware = Middleware.new(@inner, @engine)
    middleware.recorder.close
    status, _headers, body = middleware.call(env_for('/metrics/stream'))
    assert_equal 503, status
    assert_equal({ 'error' => 'too many subscribers' }, JSON.parse(read_body(body)))
  end

  def test_stream_default_snapshot_ignores_query_params
    # The recorder only sees events emitted after registration.
    middleware = Middleware.new(@inner, @engine, keepalive_interval: 0.05)
    13.times do |i|
      id = format('chatcmpl-%020d', i)
      @engine.emit(:start, { id: id, prompt_tokens: 100, limit: 64 })
      @engine.emit(:finish, { id: id, finish: 'stop' })
    end

    stream = ::FakeStream.new(limit: 3)
    middleware.call(env_for('/metrics/stream', query: 'all_requests=true&limit=100'))[2].call(stream)

    frame = stream.writes.find { |w| w.start_with?('event: snapshot') }
    payload = JSON.parse(frame.lines[1].sub('data: ', '').strip)
    assert_equal 12, payload['requests'].size
    assert_equal 13, payload['requests_kept']
  end
end
