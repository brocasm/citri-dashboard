# frozen_string_literal: true

require_relative 'test_helper'

# Info envelope: installed gem version, dashboard version, injected mode and
# GitHub update availability (TTL-cached, injectable http_get, never raises).
class InfoTest < Minitest::Test
  include Citri::Dashboard

  def test_info_shape_with_injected_http_and_mode
    wall = FakeClock.new(1766419200.0)
    calls = []
    http = lambda do |url|
      calls << url
      JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, wall_clock: -> { wall.call }, mode: 'development',
                       http_get: http, citri_repo: 'kazuho/citri',
                       dashboard_repo: 'brocasm/citri-dashboard')
    # Isolate from any real git checkout (e.g. a dev's own clone) so the
    # dashboard sha comparison stays deterministic: local_head -> nil.
    rec.define_singleton_method(:local_head) { |_kind| nil }

    info = rec.snapshot[:info]
    assert_equal %i[citri_version dashboard_version mode updates].sort, info.keys.sort
    assert_equal 'development', info[:mode]
    assert_equal Citri::Dashboard::VERSION, info[:dashboard_version]
    assert_equal %i[citri dashboard].sort, info[:updates].keys.sort
    info[:updates].each do |_name, entry|
      assert_equal %i[available latest checked_at].sort, entry.keys.sort
      assert_nil entry[:available] # no local git checkout in the test tree
      assert_equal 'a' * 40, entry[:latest]
      assert_in_delta 1766419200.0, entry[:checked_at], 0.01
    end
    assert_equal ['https://api.github.com/repos/kazuho/citri/commits?per_page=1',
                  'https://api.github.com/repos/brocasm/citri-dashboard/commits?per_page=1'], calls
  end

  def test_ttl_cache_hits_github_once_per_repo_per_window
    wall = FakeClock.new(1000.0)
    count = 0
    http = lambda do |_url|
      count += 1
      JSON.generate([{ 'sha' => 'b' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, wall_clock: -> { wall.call }, http_get: http)

    5.times { rec.snapshot[:info] }
    assert_equal 2, count # one citri + one dashboard check only

    wall.advance(Recorder::UPDATE_TTL_S - 1)
    5.times { rec.snapshot[:info] }
    assert_equal 2, count # still inside the TTL window

    wall.advance(2)
    rec.snapshot[:info]
    assert_equal 4, count # window expired: both repos re-checked
  end

  def test_available_true_when_local_checkout_differs_from_remote
    Dir.mktmpdir('citri-repo') do |dir|
      FileUtils.mkdir_p(File.join(dir, '.git'))
      File.write(File.join(dir, 'local_head.txt'), 'c' * 40)
      # Stub local_head by reopening the class is overkill; inject via a
      # recorder whose local_kind root IS this dir: monkeypatch the method.
      rec = Recorder.new(FakeEngine.new, http_get: ->(_url) { JSON.generate([{ 'sha' => 'a' * 40 }]) })
      rec.define_singleton_method(:local_head) { |_kind| File.read(File.join(dir, 'local_head.txt')).strip }
      entry = rec.snapshot[:info][:updates][:citri]
      assert_equal true, entry[:available]
      assert_equal 'a' * 40, entry[:latest]
    end
  end

  def test_available_false_when_local_checkout_matches_remote
    rec = Recorder.new(FakeEngine.new, http_get: ->(_url) { JSON.generate([{ 'sha' => 'a' * 40 }]) })
    rec.define_singleton_method(:local_head) { |_kind| 'a' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal false, entry[:available]
  end

  def test_errors_and_unexpected_payloads_yield_nil_never_raise
    rec = Recorder.new(FakeEngine.new,
                       http_get: ->(_url) { raise Errno::ECONNREFUSED, 'down' })
    entry = rec.snapshot[:info][:updates][:citri]
    assert_equal({ available: nil, latest: nil, checked_at: nil }, entry)

    bad = Recorder.new(FakeEngine.new, http_get: ->(_url) { JSON.generate({ 'message' => 'Not Found' }) })
    assert_equal({ available: nil, latest: nil, checked_at: nil }, bad.snapshot[:info][:updates][:citri])

    non_json = Recorder.new(FakeEngine.new, http_get: ->(_url) { '<html>' })
    assert_equal({ available: nil, latest: nil, checked_at: nil }, non_json.snapshot[:info][:updates][:dashboard])
  end

  def test_mode_defaults_to_production_and_injection_flows_through_middleware
    assert_equal 'production', Recorder.new(FakeEngine.new).snapshot[:info][:mode]
    mw = Citri::Dashboard::Middleware.new(build_recording_app, FakeEngine.new, mode: 'development',
                                          http_get: ->(_url) { JSON.generate([]) })
    assert_equal 'development', mw.recorder.snapshot[:info][:mode]
  end

  def test_github_get_rejects_non_github_hosts
    rec = Recorder.new(FakeEngine.new)
    assert_raises(ArgumentError) { rec.send(:github_get, 'http://api.github.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://evil.example.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://api.github.com.evil.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://api.github.com/other/x/y') }
  end
end