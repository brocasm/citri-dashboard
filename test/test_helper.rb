# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require 'citri/dashboard'

# Schema key sets (C §6.1), sorted for exact-key assertions.
ENTRY_KEYS = %i[id time duration_s finish prompt_tokens cached_tokens output_tokens
                prompt_ms decode_ms prefill_tok_s decode_tok_s error_class
                drafts_offered drafts_accepted cache_key conversation_id
                cache_session cache_cause].sort.freeze
LIVE_KEYS = %i[state busy id elapsed_s prompt_tokens prompt_processed prompt_total
               max_output_tokens output_pieces tok_s phase park].sort.freeze
TOTALS_KEYS = %i[requests prompt_tokens cached_tokens output_tokens prompt_ms
                 decode_ms drafts_offered drafts_accepted].sort.freeze
STATS_KEYS = %i[mean median p95 min max n].sort.freeze
TOP_LEVEL_KEYS = %i[engine live requests requests_kept totals stats
                    finish_counts time system info].freeze

# Duck-typed Citri engine stand-in. `observe: false` makes respond_to?(:observe)
# return false so the recorder raises ArgumentError.
class FakeEngine
  attr_reader :observers, :model_id, :context_size

  def initialize(model_id: 'TestModel', context_size: 8192,
                 properties: { modalities: { vision: true } }, observe: true)
    @observers = []
    @model_id = model_id
    @context_size = context_size
    @properties = properties
    @no_observe = !observe
  end

  def properties
    raise RuntimeError, 'boom' if @properties == :raise

    @properties || {}
  end

  def respond_to?(name, include_private = false)
    return false if name == :observe && @no_observe

    super
  end

  # `observe: false` must also make this method invisible, so respond_to? and
  # the actual call agree.
  def observe(&block)
    raise NoMethodError, 'engine does not support observe' if @no_observe

    @observers << block
    self
  end

  def emit(event, fields)
    @observers.each { |observer| observer.call(event, fields) }
  end
end

# Deterministic clock for monotonic/wall injection.
class FakeClock
  def initialize(now = 0.0)
    @now = now
    @mutex = Mutex.new
  end

  def call
    @mutex.synchronize { @now }
  end

  def advance(seconds)
    @mutex.synchronize { @now += seconds }
  end
end

# Inner app lambda capturing calls/env (used by middleware tests, Wave 2).
def build_recording_app(calls = [])
  lambda do |env|
    calls << env
    [200, { 'content-type' => 'text/plain' }, ['inner']]
  end
end

# Silence $stderr (expected `warn` output from stale-start handling etc.).
def quiet
  old = $stderr
  $stderr = StringIO.new
  begin
    yield
  ensure
    $stderr = old
  end
end
