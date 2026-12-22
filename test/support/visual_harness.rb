# frozen_string_literal: true

# Test-only visual verification harness (Phase 2, 02-PLAN §11). NEVER packaged:
# the gemspec includes only lib/**, LICENSE and README.md.
#
# Serves the real Citri::Dashboard::Middleware (default build_root) with a
# HarnessEngine on 0.0.0.0:18080 for browser captures. Because the production
# Middleware rejects non-loopback Host, the harness rewrites HTTP_HOST to
# 127.0.0.1:18080 on every request it delegates to the Middleware — a
# test-harness convenience only; production Host validation is untouched.
#
# Run (from repo root):
#   docker run --rm -p 100.144.94.151:18080:18080 -v "$PWD":/repo -w /repo \
#     ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
#                     ruby -Ilib test/support/visual_harness.rb"

require 'rack'
require 'rackup'
require 'webrick'
require 'json'

require 'citri/dashboard'
require 'citri/dashboard/middleware'

# Duck-typed engine stand-in: model_id, context_size, properties, observe(&block)
# storing observers, emit(event, fields) calling them (same shape as core).
class HarnessEngine
  attr_reader :observers, :model_id, :context_size

  def initialize(model_id: 'MuseGlimmer15/RX7900XTX', context_size: 131_072)
    @observers = []
    @model_id = model_id
    @context_size = context_size
  end

  def properties
    { modalities: { vision: true } }
  end

  def observe(&block)
    @observers << block
    self
  end

  def emit(event, fields)
    @observers.each { |observer| observer.call(event, fields) }
  end
end

# Rack app: harness control routes (any Host) + real Middleware for everything
# else, with HTTP_HOST rewritten to loopback.
class HarnessApp
  STATES = %w[idle populate prefill thinking writing tool_call error].freeze

  # `stream=delayed` body: sends the SSE retry hint, no frames, stays open —
  # captures the dashboard "connecting" state (02-PLAN §11 capture 15).
  # Rackup's WEBrick handler treats a body responding to neither `each` nor
  # `to_path` as a streaming proc and calls it with the WEBrick socket; the
  # retry hint is written immediately, then the connection is held open
  # (the test client times out first).
  class DelayedStreamBody
    def call(socket)
      socket.write("retry: 2000\n\n")
      sleep 3600
    end
  end

  def initialize
    reset!
    @closed_stream = false
    @delayed_stream = false
    @metrics_fail = false
  end

  def reset!
    @engine = HarnessEngine.new
    # The Phase 1 doubled-segment DEFAULT_BUILD_ROOT defect was fixed at
    # a19e227: the default now resolves to lib/citri/dashboard/build, so the
    # explicit build_root below is equivalent to the default.
    @middleware = Citri::Dashboard::Middleware.new(
      nil, @engine,
      build_root: File.expand_path('../../lib/citri/dashboard/build', __dir__)
    )
    @middleware.instance_variable_set(:@app, ->(env) { [404, { 'content-type' => 'text/plain' }, ['not found']] })
  end

  def call(env)
    path = env['PATH_INFO'].to_s
    case path
    when '/__harness/reset'
      reset!
      json(200, { ok: true, reset: true })
    when '/__harness/state'
      set_state(env)
    when '/__harness/mode'
      set_mode(env)
    else
      delegate(env)
    end
  end

  private

  def delegate(env)
    env = env.dup
    env['HTTP_HOST'] = '127.0.0.1:18080' # harness convenience; production guard untouched
    if env['PATH_INFO'] == '/metrics/stream' && @closed_stream
      return [503, { 'content-type' => 'text/plain' }, ['stream closed by harness']]
    end
    if env['PATH_INFO'] == '/metrics/stream' && @delayed_stream
      return [200, { 'content-type' => 'text/event-stream', 'cache-control' => 'no-store' },
              DelayedStreamBody.new]
    end
    if env['PATH_INFO'] == '/metrics' && @metrics_fail
      return [500, { 'content-type' => 'text/plain' }, ['metrics failing by harness mode']]
    end
    @middleware.call(env)
  end

  def set_state(env)
    name = Rack::Utils.parse_nested_query(env['QUERY_STRING'].to_s)['name'].to_s
    unless STATES.include?(name)
      return json(400, { error: "unknown state #{name.inspect}", allowed: STATES })
    end

    return json(200, { ok: true, state: 'idle' }) if name == 'idle'

    populate(name == 'error')
    # Leave `name` as the final live state so prefill/thinking/writing/tool_call
    # stay visible for captures.
    hold(name) unless %w[populate].include?(name)
    json(200, { ok: true, state: name })
  end

  def set_mode(env)
    query = Rack::Utils.parse_nested_query(env['QUERY_STRING'].to_s)
    stream = query['stream'].to_s
    metrics = query['metrics'].to_s
    @closed_stream = stream == 'closed'
    @delayed_stream = stream == 'delayed'
    @metrics_fail = metrics == 'fail'
    json(200, { ok: true, stream: @closed_stream ? 'closed' : (@delayed_stream ? 'delayed' : 'live'),
                metrics: @metrics_fail ? 'fail' : 'ok' })
  end

  # Emit a set of completed requests, then optionally leave one request active
  # in the requested state.
  def populate(with_error)
    e = @engine
    finish_request(e, 'chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa', finish: 'stop',
                     prompt: 2048, cached: 1000, output: 42, prefill_ms: 250.0,
                     decode_ms: 1000.0, rate: 41.0, draft_n: 7, draft_n_accepted: 4)
    finish_request(e, 'chatcmpl-bbbbbbbbbbbbbbbbbbbbbbbb', finish: 'stop',
                     prompt: 512, cached: 0, output: 128, prefill_ms: 120.0,
                     decode_ms: 3200.0, rate: 38.5, draft_n: 0, draft_n_accepted: 0)
    finish_request(e, 'chatcmpl-cccccccccccccccccccccccc', finish: 'disconnect',
                     prompt: 1024, cached: 256, output: 16, prefill_ms: 200.0,
                     decode_ms: 400.0, rate: 40.0, draft_n: 3, draft_n_accepted: 1)
    if with_error
      finish_request(e, 'chatcmpl-dddddddddddddddddddddddddd', finish: 'error',
                       error: 'RuntimeError', prompt: 1234, cached: 0, output: 0,
                       prefill_ms: 0.0, decode_ms: 0.0, rate: 0.0)
    end
  end

  # One full :start → prefill :progress → decode :progress(s) → :finish cycle.
  def finish_request(engine, id, finish:, prompt:, cached:, output:, prefill_ms:,
                      decode_ms:, rate:, draft_n: 0, draft_n_accepted: 0, error: nil)
    engine.emit(:start, { id: id, prompt_tokens: prompt, limit: 256 })
    engine.emit(:progress, { id: id, processed: prompt / 2, total: prompt })
    engine.emit(:progress, { id: id, processed: prompt, total: prompt })
    engine.emit(:progress, { id: id, field: :content })
    engine.emit(:progress, { id: id, field: :content })
    timings = { prompt_ms: prefill_ms, predicted_ms: decode_ms,
                predicted_n: output, predicted_per_second: rate,
                cache_n: cached, draft_n: draft_n, draft_n_accepted: draft_n_accepted }
    usage = if finish == 'error'
              nil
            else
              { prompt_tokens: prompt,
                prompt_tokens_details: { cached_tokens: cached } }
            end
    fields = { id: id, finish: finish, usage: usage, timings: timings }
    fields[:error] = error if error
    engine.emit(:finish, fields)
  end

  # Start a fresh request and bring it to the requested live state.
  def hold(name)
    e = @engine
    id = 'chatcmpl-eeeeeeeeeeeeeeeeeeeeeeee'
    e.emit(:start, { id: id, prompt_tokens: 4096, limit: 512 })
    case name
    when 'prefill'
      e.emit(:progress, { id: id, processed: 1024, total: 4096 })
    when 'thinking', 'writing', 'tool_call'
      e.emit(:progress, { id: id, processed: 4096, total: 4096 })
      field = { 'thinking' => :reasoning_content, 'writing' => :content,
                'tool_call' => :tool_calls }[name]
      5.times { e.emit(:progress, { id: id, field: field }) }
    end
  end

  def json(status, payload)
    [status, { 'content-type' => 'application/json; charset=utf-8',
               'cache-control' => 'no-store' }, [JSON.generate(payload)]]
  end
end

app = HarnessApp.new
runner = Rackup::Handler.get('webrick')
puts 'citri-dashboard visual harness: http://0.0.0.0:18080 (Ctrl-C to stop)'
runner.run(app, Host: '0.0.0.0', Port: 18080)
