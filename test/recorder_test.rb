# frozen_string_literal: true

require_relative 'test_helper'

class RecorderTest < Minitest::Test
  include Citri::Dashboard

  ID_A = 'chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa'
  ID_B = 'chatcmpl-bbbbbbbbbbbbbbbbbbbbbbbb'

  def test_engine_envelope_reads_model_context_vision_with_defaults
    engine = FakeEngine.new(model_id: 'MuseGlimmer15/RX7900XTX', context_size: 131072,
                            properties: { modalities: { vision: true } })
    info = Recorder.new(engine).engine_info
    assert_equal({ model: 'MuseGlimmer15/RX7900XTX', max_context: 131072, images: true }, info)

    minimal_engine = FakeEngine.new(model_id: nil, context_size: nil, properties: {})
    info = Recorder.new(minimal_engine).engine_info
    assert_nil info[:model]
    assert_nil info[:max_context]
    assert_equal false, info[:images]

    raising_engine = FakeEngine.new(model_id: 'M', context_size: 1024, properties: :raise)
    info = Recorder.new(raising_engine).engine_info
    assert_equal({ model: 'M', max_context: 1024, images: false }, info)

    assert_raises(ArgumentError) { Recorder.new(FakeEngine.new(observe: false)) }
  end

  def test_initialization_registers_exactly_one_observer
    engine = FakeEngine.new
    Recorder.new(engine)
    assert_equal 1, engine.observers.size
  end

  def test_start_sets_live_prefill_state
    engine = FakeEngine.new
    mono = FakeClock.new(100.0)
    rec = Recorder.new(engine, monotonic_clock: -> { mono.call })
    engine.emit(:start, { id: ID_A, prompt_tokens: 1234, limit: 512 })

    live = rec.snapshot[:live]
    assert_equal 'prefill', live[:state]
    assert_equal true, live[:busy]
    assert_equal ID_A, live[:id]
    assert_equal 1234, live[:prompt_tokens]
    assert_equal 0, live[:prompt_processed]
    assert_equal 1234, live[:prompt_total]
    assert_equal 512, live[:max_output_tokens]
    assert_equal 0, live[:output_pieces]
    assert_equal 0.0, live[:tok_s]
    assert_equal 'prefill', live[:phase]
    assert_nil live[:park]
    assert_equal 0.0, live[:elapsed_s]

    mono.advance(1.5)
    live = rec.snapshot[:live]
    assert_in_delta 1.5, live[:elapsed_s], 0.001
    assert_equal true, live[:busy]
  end

  def test_prefill_progress_uses_first_report_as_baseline
    engine = FakeEngine.new
    mono = FakeClock.new(100.0)
    rec = Recorder.new(engine, monotonic_clock: -> { mono.call })
    engine.emit(:start, { id: ID_A, prompt_tokens: 1200, limit: 512 })

    engine.emit(:progress, { id: ID_A, processed: 300, total: 1200 })
    live = rec.snapshot[:live]
    assert_equal 300, live[:prompt_processed]
    assert_equal 1200, live[:prompt_total]
    assert_equal 1200, live[:prompt_tokens]
    assert_equal 0.0, live[:tok_s]

    mono.advance(0.5)
    engine.emit(:progress, { id: ID_A, processed: 1000, total: 1200 })
    live = rec.snapshot[:live]
    assert_equal 1000, live[:prompt_processed]
    # Fresh rate excludes the cached baseline: (1000 - 300) / 0.5.
    assert_in_delta 1400.0, live[:tok_s], 0.01

    engine.emit(:progress, { id: ID_A, processed: 1200, total: 1200 })
    live = rec.snapshot[:live]
    assert_equal 1200, live[:prompt_processed]
    assert_equal 1200, live[:prompt_total]
  end

  def test_decode_progress_maps_field_to_phase_and_counts_pieces
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 256 })
    engine.emit(:progress, { id: ID_A, processed: 100, total: 100 })

    engine.emit(:progress, { id: ID_A, field: :reasoning_content })
    live = rec.snapshot[:live]
    assert_equal 'decode', live[:state]
    assert_equal true, live[:busy]
    assert_equal 'thinking', live[:phase]
    assert_equal 1, live[:output_pieces]
    assert_nil live[:tok_s]
    assert_equal live[:prompt_total], live[:prompt_processed]
    assert_equal 100, live[:prompt_total]
    assert_equal LIVE_KEYS, live.keys.sort

    engine.emit(:progress, { id: ID_A, field: :content })
    assert_equal 'writing', rec.snapshot[:live][:phase]

    engine.emit(:progress, { id: ID_A, field: :tool_calls })
    assert_equal 'tool_call', rec.snapshot[:live][:phase]

    engine.emit(:progress, { id: ID_A, field: :mystery_field })
    live = rec.snapshot[:live]
    assert_nil live[:phase]
    assert_equal 4, live[:output_pieces]
    assert_nil live[:tok_s]
  end

  def test_finish_records_entry_totals_stats_counts_and_resets_live
    engine = FakeEngine.new
    mono = FakeClock.new(100.0)
    wall = FakeClock.new(1766419200.0)
    rec = Recorder.new(engine, monotonic_clock: -> { mono.call }, wall_clock: -> { wall.call })

    engine.emit(:start, { id: ID_A, prompt_tokens: 1234, limit: 512 })
    mono.advance(0.25)
    engine.emit(:progress, { id: ID_A, processed: 1234, total: 1234 })
    mono.advance(2.0)
    engine.emit(:progress, { id: ID_A, field: :content })
    engine.emit(:finish, {
      id: ID_A, finish: 'stop',
      usage: { prompt_tokens: 1234, prompt_tokens_details: { cached_tokens: 1000 },
               completion_tokens: 42, total_tokens: 1276 },
      timings: { cache_n: 1000, prompt_n: 234, prompt_ms: 250.0, prompt_per_second: 936.0,
                 predicted_n: 42, predicted_ms: 1000.0, predicted_per_second: 41.0 }
    })

    snap = rec.snapshot
    assert_equal TOP_LEVEL_KEYS, snap.keys
    entry = snap[:requests].first
    assert_equal ENTRY_KEYS, entry.keys.sort
    assert_equal ID_A, entry[:id]
    assert_in_delta 1766419200.0, entry[:time], 0.01
    assert_in_delta 2.25, entry[:duration_s], 0.01
    assert_equal 'stop', entry[:finish]
    assert_equal 1234, entry[:prompt_tokens]
    assert_equal 1000, entry[:cached_tokens]
    assert_equal 42, entry[:output_tokens]
    assert_in_delta 250.0, entry[:prompt_ms], 0.01
    assert_in_delta 1000.0, entry[:decode_ms], 0.01
    assert_in_delta 936.0, entry[:prefill_tok_s], 0.01
    assert_in_delta 41.0, entry[:decode_tok_s], 0.01
    assert_nil entry[:error_class]
    assert_equal 0, entry[:drafts_offered]
    assert_equal 0, entry[:drafts_accepted]
    assert_nil entry[:cache_key]
    assert_nil entry[:conversation_id]
    assert_nil entry[:cache_session]
    assert_nil entry[:cache_cause]

    totals = snap[:totals]
    assert_equal TOTALS_KEYS, totals.keys.sort
    assert_equal 1, totals[:requests]
    assert_equal 1234, totals[:prompt_tokens]
    assert_equal 1000, totals[:cached_tokens]
    assert_equal 42, totals[:output_tokens]
    assert_in_delta 250.0, totals[:prompt_ms], 0.01
    assert_in_delta 1000.0, totals[:decode_ms], 0.01
    assert_equal 0, totals[:drafts_offered]
    assert_equal 0, totals[:drafts_accepted]

    stats = snap[:stats]
    one = { mean: 41.0, median: 41.0, p95: 41.0, min: 41.0, max: 41.0, n: 1 }
    assert_equal STATS_KEYS, stats[:decode_tok_s].keys.sort
    assert_equal one, stats[:decode_tok_s]
    prompt_one = { mean: 936.0, median: 936.0, p95: 936.0, min: 936.0, max: 936.0, n: 1 }
    assert_equal prompt_one, stats[:prompt_tok_s]
    wall_one = { mean: 2.25, median: 2.25, p95: 2.25, min: 2.25, max: 2.25, n: 1 }
    assert_equal wall_one, stats[:wall_s]

    assert_equal({ 'stop' => 1 }, snap[:finish_counts])

    live = snap[:live]
    assert_equal 'idle', live[:state]
    assert_equal false, live[:busy]
    assert_nil live[:id]
    assert_equal 0.0, live[:elapsed_s]
    assert_equal 1234, live[:prompt_tokens]
    assert_equal 0, live[:prompt_processed]
    assert_equal 0, live[:prompt_total]
    assert_nil live[:max_output_tokens]
    assert_equal 0, live[:output_pieces]
    assert_equal 0.0, live[:tok_s]
    assert_nil live[:phase]
    assert_nil live[:park]
    assert_equal 1, snap[:requests_kept]
    assert_in_delta 1766419200.0, snap[:time], 0.01
  end

  def test_drafts_present_and_absent
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 10 })
    engine.emit(:finish, { id: ID_A, finish: 'stop', usage: nil,
                           timings: { predicted_n: 8, predicted_ms: 100.0,
                                      predicted_per_second: 80.0,
                                      draft_n: 7, draft_n_accepted: 4 } })
    entry = rec.snapshot[:requests].first
    assert_equal 7, entry[:drafts_offered]
    assert_equal 4, entry[:drafts_accepted]
    totals = rec.snapshot[:totals]
    assert_equal 7, totals[:drafts_offered]
    assert_equal 4, totals[:drafts_accepted]

    engine2 = FakeEngine.new
    rec2 = Recorder.new(engine2)
    engine2.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 10 })
    engine2.emit(:finish, { id: ID_A, finish: 'stop', usage: nil, timings: { predicted_n: 3 } })
    entry2 = rec2.snapshot[:requests].first
    assert_equal 0, entry2[:drafts_offered]
    assert_equal 0, entry2[:drafts_accepted]
    totals2 = rec2.snapshot[:totals]
    assert_equal 0, totals2[:drafts_offered]
    assert_equal 0, totals2[:drafts_accepted]
  end

  def test_error_finish_before_prompt_records_zero_rates_and_error_class
    engine = FakeEngine.new
    mono = FakeClock.new(100.0)
    rec = Recorder.new(engine, monotonic_clock: -> { mono.call })
    engine.emit(:start, { id: ID_A, prompt_tokens: 1234, limit: 512 })
    mono.advance(0.1)
    engine.emit(:finish, { id: ID_A, finish: 'error', usage: nil, timings: nil,
                           error: 'RuntimeError' })

    entry = rec.snapshot[:requests].first
    assert_equal 1234, entry[:prompt_tokens]
    assert_equal 0, entry[:cached_tokens]
    assert_equal 0, entry[:output_tokens]
    assert_in_delta 0.0, entry[:prompt_ms], 0.001
    assert_in_delta 0.0, entry[:decode_ms], 0.001
    assert_in_delta 0.0, entry[:prefill_tok_s], 0.001
    assert_in_delta 0.0, entry[:decode_tok_s], 0.001
    assert_equal 'error', entry[:finish]
    assert_equal 'RuntimeError', entry[:error_class]
    assert_in_delta 0.1, entry[:duration_s], 0.001

    live = rec.snapshot[:live]
    assert_equal 'idle', live[:state]
    assert_equal 1234, live[:prompt_tokens]
  end

  def test_error_finish_after_partial_decode_keeps_partial_counters
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 256 })
    engine.emit(:progress, { id: ID_A, processed: 100, total: 100 })
    engine.emit(:progress, { id: ID_A, field: :content })
    engine.emit(:progress, { id: ID_A, field: :content })
    engine.emit(:finish, { id: ID_A, finish: 'error', usage: nil,
                           timings: { predicted_n: 2, predicted_ms: 50.0,
                                      predicted_per_second: 40.0 },
                           error: 'IOError' })

    entry = rec.snapshot[:requests].first
    assert_equal 100, entry[:prompt_tokens]
    assert_equal 0, entry[:cached_tokens]
    assert_equal 2, entry[:output_tokens]
    assert_in_delta 50.0, entry[:decode_ms], 0.01
    assert_in_delta 40.0, entry[:decode_tok_s], 0.01
    assert_equal 'error', entry[:finish]
    assert_equal 'IOError', entry[:error_class]

    live = rec.snapshot[:live]
    assert_equal 'idle', live[:state]
    assert_equal 0, live[:output_pieces]
  end

  def test_disconnect_finish_has_nil_error_class_and_finish_disconnect
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 10 })
    engine.emit(:finish, { id: ID_A, finish: 'disconnect', usage: nil, timings: nil,
                           error: nil })

    entry = rec.snapshot[:requests].first
    assert_equal 'disconnect', entry[:finish]
    assert_nil entry[:error_class]
    assert_equal 1, rec.snapshot[:totals][:requests]
    assert_equal({ 'disconnect' => 1 }, rec.snapshot[:finish_counts])
    assert_equal 'idle', rec.snapshot[:live][:state]
  end

  def test_unknown_ids_duplicate_finish_and_progress_after_finish_ignored
    engine = FakeEngine.new
    quiet do
      rec = Recorder.new(engine)
      engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 10 })
      engine.emit(:progress, { id: ID_B, processed: 5, total: 10 })
      live = rec.snapshot[:live]
      assert_equal ID_A, live[:id]
      assert_equal 0, live[:prompt_processed]

      engine.emit(:finish, { id: ID_A, finish: 'stop' })
      engine.emit(:finish, { id: ID_A, finish: 'stop' })
      engine.emit(:progress, { id: ID_A, field: :content })
      engine.emit(:progress, { id: ID_B, processed: 5, total: 10 })
      engine.emit(:finish, { id: ID_B, finish: 'stop' })
      engine.emit(:start, { id: 42, prompt_tokens: 5 })

      snap = rec.snapshot
      assert_equal 1, snap[:requests_kept]
      assert_equal ID_A, snap[:requests].first[:id]
      assert_equal 'idle', snap[:live][:state]
      assert_nil snap[:live][:id]
    end
  end

  def test_new_start_while_busy_discards_stale_live_without_history
    engine = FakeEngine.new
    quiet do
      rec = Recorder.new(engine)
      engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 10 })
      engine.emit(:progress, { id: ID_A, processed: 50, total: 100 })
      engine.emit(:start, { id: ID_B, prompt_tokens: 200, limit: 20 })

      snap = rec.snapshot
      assert_equal 0, snap[:requests_kept]
      live = snap[:live]
      assert_equal ID_B, live[:id]
      assert_equal 'prefill', live[:state]
      assert_equal 200, live[:prompt_tokens]
      assert_equal 0, live[:prompt_processed]
      assert_equal 200, live[:prompt_total]
      assert_equal 20, live[:max_output_tokens]
    end
  end

  def test_history_cap_and_snapshot_caps
    engine = FakeEngine.new
    wall = FakeClock.new(1766419200.0)
    rec = Recorder.new(engine, wall_clock: -> { wall.call })
    assert_equal 500, rec.history_limit
    assert_equal 12, rec.snapshot_limit
    assert_equal 8, rec.max_subscribers
    assert_equal 15.0, rec.keepalive_interval
    assert_equal 0.1, rec.min_interval

    505.times do |i|
      id = "cmpl-#{i}"
      engine.emit(:start, { id: id, prompt_tokens: 10 + i, limit: 8 })
      engine.emit(:finish, { id: id, finish: 'stop' })
    end

    snap = rec.snapshot
    assert_equal 500, snap[:requests_kept]
    entries = snap[:requests]
    assert_equal 12, entries.size
    assert_equal 'cmpl-504', entries.first[:id]
    assert_equal 'cmpl-493', entries.last[:id]

    limited = rec.snapshot(limit: 2)
    assert_equal 2, limited[:requests].size
    assert_equal 'cmpl-504', limited[:requests].first[:id]
    assert_equal 500, limited[:requests_kept]

    assert_equal 12, rec.snapshot(limit: 0)[:requests].size
    assert_equal 12, rec.snapshot(limit: -1)[:requests].size
    assert_equal 12, rec.snapshot(limit: 'bogus')[:requests].size
    assert_equal 12, rec.snapshot(limit: nil)[:requests].size

    big = rec.snapshot(limit: 10_000)
    assert_equal 500, big[:requests].size
    assert_equal 'cmpl-504', big[:requests].first[:id]
    assert_equal 'cmpl-5', big[:requests].last[:id]

    all = rec.snapshot(all_requests: true)
    assert_equal 500, all[:requests].size
    assert_equal 500, rec.snapshot(all_requests: true, limit: 0)[:requests].size
    assert_equal 500, rec.snapshot(all_requests: true, limit: 'x')[:requests].size
    assert_equal 3, rec.snapshot(all_requests: true, limit: 3)[:requests].size

    snap = rec.snapshot
    snap[:requests].first[:finish] = 'tampered'
    snap[:totals][:requests] = 999
    snap[:live][:state] = 'decode'
    fresh = rec.snapshot
    assert_equal 'stop', fresh[:requests].first[:finish]
    # totals are cumulative since process start, not capped with history.
    assert_equal 505, fresh[:totals][:requests]
    assert_equal 'idle', fresh[:live][:state]

    wall.advance(5.0)
    assert_in_delta 1766419205.0, rec.snapshot[:time], 0.01
  end

  def test_stats_exclude_non_positive_and_empty_history_is_zeroed
    engine = FakeEngine.new
    mono = FakeClock.new(100.0)
    rec = Recorder.new(engine, monotonic_clock: -> { mono.call })

    engine.emit(:start, { id: 'a1', prompt_tokens: 10, limit: 8 })
    mono.advance(0.5)
    engine.emit(:finish, { id: 'a1', finish: 'stop', usage: nil, timings: {} })

    engine.emit(:start, { id: 'a2', prompt_tokens: 10, limit: 8 })
    mono.advance(1.5)
    engine.emit(:finish, { id: 'a2', finish: 'stop', usage: nil,
                           timings: { predicted_per_second: 10.0, prompt_ms: 100.0 } })

    engine.emit(:start, { id: 'a3', prompt_tokens: 100, limit: 8 })
    mono.advance(0.5)
    engine.emit(:finish, {
      id: 'a3', finish: 'stop',
      usage: { prompt_tokens: 100, prompt_tokens_details: { cached_tokens: 0 } },
      timings: { predicted_per_second: 30.0, prompt_ms: 50.0 }
    })

    stats = rec.snapshot[:stats]
    decode = stats[:decode_tok_s]
    assert_equal 2, decode[:n]
    assert_in_delta 20.0, decode[:mean], 0.01
    assert_in_delta 20.0, decode[:median], 0.01
    assert_in_delta 29.0, decode[:p95], 0.01
    assert_in_delta 10.0, decode[:min], 0.01
    assert_in_delta 30.0, decode[:max], 0.01

    prompt = stats[:prompt_tok_s]
    assert_equal 2, prompt[:n]
    assert_in_delta 1050.0, prompt[:mean], 0.01
    assert_in_delta 1905.0, prompt[:p95], 0.01
    assert_in_delta 100.0, prompt[:min], 0.01
    assert_in_delta 2000.0, prompt[:max], 0.01

    wall = stats[:wall_s]
    assert_equal 3, wall[:n]
    assert_in_delta 0.83, wall[:mean], 0.01
    assert_in_delta 0.5, wall[:median], 0.01
    assert_in_delta 1.4, wall[:p95], 0.01
    assert_in_delta 0.5, wall[:min], 0.01
    assert_in_delta 1.5, wall[:max], 0.01

    empty = Recorder.new(FakeEngine.new)
    zeroed = { mean: 0.0, median: 0.0, p95: 0.0, min: 0.0, max: 0.0, n: 0 }
    %i[decode_tok_s prompt_tok_s wall_s].each do |key|
      assert_equal zeroed, empty.snapshot[:stats][key]
    end
    assert_equal({}, empty.snapshot[:finish_counts])
    assert_equal 0, empty.snapshot[:totals][:requests]
    assert_equal 'idle', empty.snapshot[:live][:state]
    assert_equal 0, empty.snapshot[:live][:prompt_tokens]
  end

  def test_optional_cache_fields_null_without_hook
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: ID_A, prompt_tokens: 100, limit: 8 })
    engine.emit(:progress, { id: ID_A, processed: 100, total: 100 })
    assert_nil rec.snapshot[:live][:park]
    engine.emit(:finish, { id: ID_A, finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 0 } } })

    entry = rec.snapshot[:requests].first
    assert_nil entry[:cache_key]
    assert_nil entry[:conversation_id]
    assert_nil entry[:cache_session]
    assert_nil entry[:cache_cause]
    assert_nil rec.snapshot[:live][:park]
  end

  def test_optional_cache_fields_surface_when_present
    # Keyless with cache_session hook: cold_start, then prefix_diverged after a hit.
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    engine.emit(:start, { id: 'k1', prompt_tokens: 100, limit: 8 })
    engine.emit(:progress, { id: 'k1', processed: 100, total: 100, cache_session: 3 })
    assert_equal 3, rec.snapshot[:live][:park]
    engine.emit(:finish, { id: 'k1', finish: 'stop' })
    e1 = rec.snapshot[:requests].first
    assert_equal 3, e1[:cache_session]
    assert_nil e1[:cache_key]
    assert_nil e1[:conversation_id]
    assert_equal 'cold_start', e1[:cache_cause]

    engine.emit(:start, { id: 'k2', prompt_tokens: 100, limit: 8 })
    engine.emit(:progress, { id: 'k2', processed: 100, total: 100, cache_session: 3 })
    engine.emit(:finish, { id: 'k2', finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 0 } } })
    e2 = rec.snapshot[:requests].first
    assert_equal 3, e2[:cache_session]
    assert_equal 'cold_start', e2[:cache_cause]

    engine.emit(:start, { id: 'k3', prompt_tokens: 100, limit: 8 })
    engine.emit(:progress, { id: 'k3', processed: 100, total: 100, cache_session: 3 })
    engine.emit(:finish, { id: 'k3', finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 100 } } })
    e3 = rec.snapshot[:requests].first
    assert_nil e3[:cache_cause]

    engine.emit(:start, { id: 'k4', prompt_tokens: 100, limit: 8 })
    engine.emit(:progress, { id: 'k4', processed: 100, total: 100, cache_session: 3 })
    engine.emit(:finish, { id: 'k4', finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 0 } } })
    e4 = rec.snapshot[:requests].first
    assert_equal 'prefix_diverged', e4[:cache_cause]

    # finish-level cache_session wins over nothing held from start/progress.
    engine.emit(:start, { id: 'k5', prompt_tokens: 100, limit: 8 })
    engine.emit(:finish, { id: 'k5', finish: 'stop', cache_session: 9 })
    e5 = rec.snapshot[:requests].first
    assert_equal 9, e5[:cache_session]
    assert_equal 'cold_start', e5[:cache_cause]

    # Keyed: cache_key/conversation_id on :start, key_changed then prefix_diverged.
    engine2 = FakeEngine.new
    rec2 = Recorder.new(engine2)
    engine2.emit(:start, { id: 'c1', prompt_tokens: 100, limit: 8,
                           cache_key: 'proj-x', conversation_id: 'conv-1' })
    engine2.emit(:finish, { id: 'c1', finish: 'stop' })
    c1 = rec2.snapshot[:requests].first
    assert_equal 'proj-x', c1[:cache_key]
    assert_equal 'conv-1', c1[:conversation_id]
    assert_nil c1[:cache_session]
    assert_equal 'key_changed', c1[:cache_cause]

    engine2.emit(:start, { id: 'c2', prompt_tokens: 100, limit: 8, cache_key: 'proj-x' })
    engine2.emit(:finish, { id: 'c2', finish: 'stop', cache_key: 'proj-x', cache_session: nil })
    c2 = rec2.snapshot[:requests].first
    assert_equal 'proj-x', c2[:cache_key]
    assert_nil c2[:cache_session]
    assert_equal 'key_changed', c2[:cache_cause]

    engine2.emit(:start, { id: 'c3', prompt_tokens: 100, limit: 8, cache_key: 'proj-x' })
    engine2.emit(:finish, { id: 'c3', finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 100 } } })
    assert_nil rec2.snapshot[:requests].first[:cache_cause]

    engine2.emit(:start, { id: 'c4', prompt_tokens: 100, limit: 8, cache_key: 'proj-x' })
    engine2.emit(:finish, { id: 'c4', finish: 'stop',
                           usage: { prompt_tokens: 100,
                                    prompt_tokens_details: { cached_tokens: 0 } } })
    assert_equal 'prefix_diverged', rec2.snapshot[:requests].first[:cache_cause]
  end

  def test_poisoned_fields_are_whitelisted_sanitized_and_capped
    engine = FakeEngine.new
    rec = Recorder.new(engine)
    quiet do
      raw_id = "id\x00\n" + ('y' * 300)
      engine.emit(:start, {
        id: raw_id, prompt_tokens: 'lots', limit: { evil: true },
        content: 'SECRET PROMPT TEXT', secret: '<script>bad()</script>',
        nested: { deep: [1, 2] }
      })
      sanitized_id = 'id' + ('y' * 254)
      live = rec.snapshot[:live]
      assert_equal sanitized_id, live[:id]
      assert_operator live[:id].bytesize, :<=, 256
      assert_equal 0, live[:prompt_tokens]
      assert_nil live[:max_output_tokens]

      engine.emit(:progress, { id: sanitized_id, processed: 'abc', total: Float::NAN })
      live = rec.snapshot[:live]
      assert_equal 0, live[:prompt_processed]
      assert_equal 0, live[:prompt_total]

      raw_error = "RuntimeError\nCaused by: <b>secret</b>" + ('z' * 300)
      raw_finish = "st\x7Fop" + ('f' * 100)
      engine.emit(:finish, {
        id: sanitized_id, finish: raw_finish, error: raw_error,
        cache_key: "key\x01" + ('k' * 300), conversation_id: 42
      })
      entry = rec.snapshot[:requests].first
      expected_finish = ('stop' + ('f' * 100))[0, 64]
      assert_equal expected_finish, entry[:finish]
      assert_operator entry[:finish].bytesize, :<=, 64
      expected_error = ("RuntimeErrorCaused by: <b>secret</b>" + ('z' * 300))[0, 200]
      assert_equal expected_error, entry[:error_class]
      assert_operator entry[:error_class].bytesize, :<=, 200
      expected_key = ('key' + ('k' * 300))[0, 256]
      assert_equal expected_key, entry[:cache_key]
      assert_nil entry[:conversation_id]
      assert_equal ENTRY_KEYS, entry.keys.sort

      json = JSON.generate(rec.snapshot)
      refute_includes json, 'SECRET PROMPT TEXT'
      refute_includes json, 'bad()'

      engine.emit(:start, { id: 'inf', prompt_tokens: Float::INFINITY, limit: 8 })
      assert_equal 0, rec.snapshot[:live][:prompt_tokens]

      engine.emit(:start, { id: String.new("abc\xff", encoding: Encoding::ASCII_8BIT).force_encoding('UTF-8'), prompt_tokens: 5, limit: 8 })
      live = rec.snapshot[:live]
      assert_equal 'abc', live[:id]
      assert_equal Encoding::UTF_8, live[:id].encoding
      assert live[:id].valid_encoding?

      engine.emit(:finish, { id: 'abc', finish: 123, error: 42 })
      entry = rec.snapshot[:requests].first
      assert_equal 'unknown', entry[:finish]
      assert_nil entry[:error_class]

      rec.record(:start, 'not a hash')
      rec.record(:bogus_event, { id: 'x' })
      rec.record(nil, nil)
    end
  end

  def test_concurrent_record_and_snapshot_remain_consistent
    engine = FakeEngine.new
    rec = Recorder.new(engine, history_limit: 50, max_subscribers: 4)
    errors = Queue.new
    quiet do
      producers = 3.times.map do |t|
        Thread.new do
          begin
            100.times do |i|
              id = "cmpl-#{t}-#{i}"
              engine.emit(:start, { id: id, prompt_tokens: 10, limit: 8 })
              engine.emit(:progress, { id: id, processed: 10, total: 10 })
              engine.emit(:progress, { id: id, field: :content })
              engine.emit(:finish, { id: id, finish: 'stop',
                                    timings: { predicted_per_second: 5.0, prompt_ms: 20.0 } })
            end
          rescue StandardError => e
            errors << e
          end
        end
      end
      reader = Thread.new do
        begin
          200.times do
            snap = rec.snapshot
            JSON.parse(JSON.generate(snap))
            unless %w[idle prefill decode].include?(snap[:live][:state])
              raise "bad live state #{snap[:live][:state]}"
            end
            raise 'requests_kept over cap' if snap[:requests_kept] > 50
          end
        rescue StandardError => e
          errors << e
        end
      end
      subscriber = Thread.new do
        begin
          50.times do
            rec.reserve_subscriber
            rec.release_subscriber
          end
        rescue StandardError => e
          errors << e
        end
      end
      (producers + [reader, subscriber]).each(&:join)
    end
    collected = []
    collected << errors.pop until errors.empty?
    assert_empty collected
    assert_equal 0, rec.subscriber_count
    assert_operator rec.snapshot[:requests_kept], :<=, 50
    rec.snapshot[:requests].each do |entry|
      assert_equal ENTRY_KEYS, entry.keys.sort
      assert_equal 'stop', entry[:finish]
    end
  end

  def test_system_memory_from_meminfo_and_stubbed_rss
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'meminfo')
      File.write(path, <<~MEMINFO)
        MemTotal:       16384000 kB
        MemFree:         1000000 kB
        MemAvailable:    4194304 kB
      MEMINFO
      rec = Recorder.new(FakeEngine.new, meminfo_path: path, rss_kb: -> { 12_345 },
                         engine_rss_reader: -> { "VmRSS:     555 kB\n" })
      assert_equal({ total_kb: 16_384_000, available_kb: 4_194_304, process_rss_kb: 12_345,
                     engine_rss_kb: 555 },
                   rec.snapshot[:system])
    end
  end

  def test_system_memory_missing_file_falls_back_to_nil_without_raising
    rec = Recorder.new(FakeEngine.new, meminfo_path: '/nonexistent/meminfo', rss_kb: -> { 9999 },
                       engine_rss_reader: -> { "VmRSS:     555 kB\n" })
    assert_equal({ total_kb: nil, available_kb: nil, process_rss_kb: 9999,
                   engine_rss_kb: 555 }, rec.snapshot[:system])
  end

  # HF16 Option B: engine child VmRSS (reader injected; /proc/<pid>/status shape).
  def test_system_memory_includes_engine_rss_from_child_reader
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'meminfo')
      File.write(path, "MemTotal:       16384000 kB\nMemAvailable:    4194304 kB\n")
      status = File.join(dir, 'engine-status')
      File.write(status, "Name: rackup\nVmRSS:     204800 kB\n")
      rec = Recorder.new(FakeEngine.new, meminfo_path: path, rss_kb: -> { 12_345 },
                         engine_rss_reader: -> { File.read(status) })
      system = rec.snapshot[:system]
      assert_equal 204_800, system[:engine_rss_kb]
      assert_equal 12_345, system[:process_rss_kb]
    end
  end

  def test_engine_rss_reader_failure_yields_nil_without_raising
    rec = Recorder.new(FakeEngine.new, meminfo_path: '/nonexistent/meminfo',
                       engine_rss_reader: -> { raise Errno::ENOENT, 'no such pid' })
    assert_nil rec.snapshot[:system][:engine_rss_kb]
  end

  # Both keys always present: engine defaults to self RSS when no reader is
  # configured (deployed .ru files without a reader must not render '—').
  def test_engine_rss_key_present_and_defaults_to_self_when_no_reader_configured
    rec = Recorder.new(FakeEngine.new, meminfo_path: '/nonexistent/meminfo')
    system = rec.snapshot[:system]
    assert system.key?(:engine_rss_kb)
    # The default is this process's own VmRSS, read from /proc again by the
    # assertion — exact equality between two live reads is a race (RSS
    # shifts by a page or two; this failed an otherwise green CI run), so
    # assert the same source within a generous window.
    own = rec.send(:self_process_rss_kb)
    skip 'no /proc in test environment' if own.nil? || system[:engine_rss_kb].nil?
    assert_in_delta own, system[:engine_rss_kb], 65_536
  end

  def test_system_memory_missing_memavailable_is_nil_not_fabricated
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'meminfo')
      File.write(path, "MemTotal:       16384000 kB\nMemFree:         1000000 kB\n")
      rec = Recorder.new(FakeEngine.new, meminfo_path: path, rss_kb: -> { 777 },
                         engine_rss_reader: -> { "VmRSS:     555 kB\n" })
      assert_equal({ total_kb: 16_384_000, available_kb: nil, process_rss_kb: 777,
                     engine_rss_kb: 555 }, rec.snapshot[:system])
    end
  end

  def test_default_rss_lambda_reads_proc_status_without_getrusage
    rss = Recorder.new(FakeEngine.new).send(:self_process_rss_kb)
    skip 'no /proc in test environment' if rss.nil?
    assert_kind_of Integer, rss
    assert_operator rss, :>, 0
  end

  def test_rss_lambda_failure_yields_nil_without_raising
    rec = Recorder.new(FakeEngine.new, meminfo_path: '/nonexistent/meminfo',
                       rss_kb: -> { raise NoMethodError, "undefined method 'getrusage'" },
                       engine_rss_reader: -> { "VmRSS:     555 kB\n" })
    assert_equal({ total_kb: nil, available_kb: nil, process_rss_kb: nil,
                   engine_rss_kb: 555 }, rec.snapshot[:system])
  end

  def test_close_flag_is_idempotent
    rec = Recorder.new(FakeEngine.new)
    assert_equal false, rec.closing?
    rec.close
    assert_equal true, rec.closing?
    rec.close
    assert_equal true, rec.closing?
  end

  def test_close_wakes_blocked_wait_without_clock_advance
    rec = Recorder.new(FakeEngine.new)
    result = Queue.new
    waiter = Thread.new { result << rec.wait(rec.version, 30) }
    sleep 0.1
    rec.close
    assert waiter.join(1), 'blocked wait did not wake within 1s of close'
    assert_equal rec.version, result.pop
  end

  def test_reserve_subscriber_refused_after_close_and_record_still_safe
    rec = Recorder.new(FakeEngine.new)
    assert_equal true, rec.reserve_subscriber
    rec.release_subscriber
    rec.close
    assert_equal false, rec.reserve_subscriber
    rec.record(:start, { id: 'x', prompt_tokens: 1 }) # must not raise after close
    assert_equal true, rec.closing?
  end
end
