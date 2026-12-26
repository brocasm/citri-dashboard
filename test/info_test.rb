# frozen_string_literal: true

require_relative 'test_helper'

# Info envelope: installed gem version, dashboard version, injected mode and
# GitHub update availability (TTL-cached, injectable http_get, never raises).
class InfoTest < Minitest::Test
  include Citri::Dashboard

  # releases/latest newer tag than installed VERSION → available: true (gem
  # installs have no .git, so the sha fallback can never answer).
  def test_available_true_when_latest_release_tag_newer_than_installed
    http = ->(url) { url.end_with?('/releases/latest') ? JSON.generate('tag_name' => 'v9.9.9') : raise('no fallback expected') }
    rec = Recorder.new(FakeEngine.new, http_get: http, dashboard_repo: 'brocasm/citri-server')
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal true, entry[:available]
    assert_equal 'v9.9.9', entry[:latest]
    assert_in_delta 0.0, entry[:checked_at] - Time.now.to_f, 60
  end

  # Same/older release tag (leading 'v' stripped, numeric compare) → false.
  def test_available_false_when_latest_release_tag_not_newer
    %w[v0.1.0 0.0.1].each do |tag|
      http = ->(url) { url.end_with?('/releases/latest') ? JSON.generate('tag_name' => tag) : raise('no fallback expected') }
      rec = Recorder.new(FakeEngine.new, http_get: http, dashboard_repo: 'brocasm/citri-server')
      assert_equal false, rec.snapshot[:info][:updates][:dashboard][:available], tag
    end
  end

  # Releases fetch raises → fall back to commit-sha vs local_head comparison.
  def test_release_failure_falls_back_to_commit_sha_comparison
    http = lambda do |url|
      raise Errno::ECONNREFUSED, 'down' if url.end_with?('/releases/latest')

      JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, http_get: http)
    rec.define_singleton_method(:local_head) { |_kind| 'c' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal true, entry[:available]
    assert_equal 'a' * 40, entry[:latest]
  end

  # Release payload without tag_name → fall back to commit-sha comparison.
  def test_release_payload_without_tag_name_falls_back_to_commits
    http = lambda do |url|
      url.end_with?('/releases/latest') ? JSON.generate({ 'message' => 'Not Found' }) : JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, http_get: http)
    rec.define_singleton_method(:local_head) { |_kind| 'a' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal false, entry[:available]
    assert_equal 'a' * 40, entry[:latest]
  end

  # Installed version unknown (citri gem absent → installed_gem_version nil)
  # → never fabricate: available stays nil even with a newer release tag.
  def test_uninstalled_citri_yields_nil_despite_newer_release_tag
    http = ->(url) { url.end_with?('/releases/latest') ? JSON.generate('tag_name' => 'v99.0.0') : raise('no fallback expected') }
    rec = Recorder.new(FakeEngine.new, http_get: http)
    rec.define_singleton_method(:installed_gem_version) { nil }
    assert_nil rec.snapshot[:info][:updates][:citri][:available]
  end

  def test_info_shape_with_injected_http_and_mode
    wall = FakeClock.new(1766419200.0)
    calls = []
    http = lambda do |url|
      calls << url
      # releases/latest raises → commit-sha fallback, as before.
      raise Errno::ECONNREFUSED, 'down' if url.end_with?('/releases/latest')

      JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, wall_clock: -> { wall.call }, mode: 'development',
                       http_get: http, citri_repo: 'kazuho/citri',
                       dashboard_repo: 'brocasm/citri-server')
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
    assert_equal ['https://api.github.com/repos/kazuho/citri/releases/latest',
                  'https://api.github.com/repos/kazuho/citri/commits?per_page=1',
                  'https://api.github.com/repos/brocasm/citri-server/releases/latest',
                  'https://api.github.com/repos/brocasm/citri-server/commits?per_page=1'], calls
  end

  def test_ttl_cache_hits_github_once_per_repo_per_window
    wall = FakeClock.new(1000.0)
    count = 0
    http = lambda do |url|
      count += 1
      url.end_with?('/releases/latest') ? raise('rate limited') : JSON.generate([{ 'sha' => 'b' * 40 }])
    end
    rec = Recorder.new(FakeEngine.new, wall_clock: -> { wall.call }, http_get: http)

    5.times { rec.snapshot[:info] }
    assert_equal 4, count # one releases + one commits check per repo

    wall.advance(Recorder::UPDATE_TTL_S - 1)
    5.times { rec.snapshot[:info] }
    assert_equal 4, count # still inside the TTL window

    wall.advance(2)
    rec.snapshot[:info]
    assert_equal 8, count # window expired: both repos re-checked
  end

  def test_available_true_when_local_checkout_differs_from_remote
    Dir.mktmpdir('citri-repo') do |dir|
      FileUtils.mkdir_p(File.join(dir, '.git'))
      File.write(File.join(dir, 'local_head.txt'), 'c' * 40)
      # Stub local_head by reopening the class is overkill; inject via a
      # recorder whose local_kind root IS this dir: monkeypatch the method.
      http = ->(url) { url.end_with?('/releases/latest') ? raise('down') : JSON.generate([{ 'sha' => 'a' * 40 }]) }
      rec = Recorder.new(FakeEngine.new, http_get: http)
      rec.define_singleton_method(:local_head) { |_kind| File.read(File.join(dir, 'local_head.txt')).strip }
      entry = rec.snapshot[:info][:updates][:citri]
      assert_equal true, entry[:available]
      assert_equal 'a' * 40, entry[:latest]
    end
  end

  def test_available_false_when_local_checkout_matches_remote
    http = ->(url) { url.end_with?('/releases/latest') ? raise('down') : JSON.generate([{ 'sha' => 'a' * 40 }]) }
    rec = Recorder.new(FakeEngine.new, http_get: http)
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

  # Builds a redirect response double (real class, so #is_a?(HTTPRedirection)
  # is genuine) whose Location header points at `location`.
  def redirect_response(location)
    resp = Net::HTTPMovedPermanently.allocate
    resp.define_singleton_method(:[]) { |_key| location }
    resp
  end

  def ok_response(body)
    resp = Net::HTTPSuccess.allocate
    resp.define_singleton_method(:body) { body }
    resp
  end

  # A 301 from the renamed repo is followed to the final https URL.
  def test_github_get_follows_301_redirect_to_final_url
    final = 'https://api.github.com/repos/brocasm/citri-server/releases/latest'
    seen = []
    responses = [
      redirect_response(final),
      ok_response(JSON.generate('tag_name' => 'v0.2.0'))
    ]
    queue = responses.dup
    seen_http = Object.new
    seen_http.define_singleton_method(:request) do |req|
      seen << req.uri.to_s
      queue.shift
    end
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(seen_http) }
    begin
      assert_equal JSON.generate('tag_name' => 'v0.2.0'),
                   Recorder.new(FakeEngine.new).send(:github_get, 'https://api.github.com/repos/brocasm/citri-dashboard/releases/latest')
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
    assert_equal ['https://api.github.com/repos/brocasm/citri-dashboard/releases/latest', final], seen
  end

  # A redirect to a non-github host is rejected, not followed.
  def test_github_get_rejects_redirect_to_non_github_host
    responses = [redirect_response('https://evil.example.com/repos/x/y')]
    queue = responses.dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(ArgumentError) do
        Recorder.new(FakeEngine.new).send(:github_get, 'https://api.github.com/repos/x/y/releases/latest')
      end
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  # More than 3 redirects is refused rather than looped forever.
  def test_github_get_refuses_redirect_loop_beyond_three_hops
    responses = Array.new(5) { redirect_response('https://api.github.com/repos/x/y/releases/latest') }
    queue = responses.dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) do
        Recorder.new(FakeEngine.new).send(:github_get, 'https://api.github.com/repos/x/y/releases/latest')
      end
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end
end