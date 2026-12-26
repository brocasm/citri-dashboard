# frozen_string_literal: true

require_relative 'test_helper'

# Info envelope: installed gem version, dashboard version, injected mode,
# RubyGems update availability for citri + backends (TTL-cached, injectable
# rubygems_http_get, never raises) and GitHub availability for the dashboard.
# Minimal installed-spec double: version + files list (engine_gem checks it).
# Top-level (not a test-class method) because define_singleton_method blocks
# run with self = the Recorder, so a helper call would raise inside the stub.
SpecStub = Struct.new(:version, :files)

class InfoTest < Minitest::Test
  include Citri::Dashboard

  # Every Recorder that reaches snapshot[:info] gets config_dir: false and a
  # RubyGems stub, so tests never hit the network or the host config dir.
  def info_recorder(**opts)
    Recorder.new(FakeEngine.new, config_dir: false,
                 rubygems_http_get: ->(url) { raise Errno::ECONNREFUSED, url }, **opts)
  end

  # RubyGems stub answering a fixed version for any gem.
  def rg_version(version)
    ->(_url) { JSON.generate('version' => version) }
  end

  # GitHub stub answering a releases/latest tag_name, no fallback expected.
  def gh_tag(tag)
    ->(url) { url.end_with?('/releases/latest') ? JSON.generate('tag_name' => tag) : raise('no fallback expected') }
  end

  def spec_stub(version, files: [])
    SpecStub.new(version, files)
  end

  # --- GitHub dashboard checks (kept, retargeted at updates[:dashboard]) ---

  # releases/latest newer tag than installed VERSION → available: true (gem
  # installs have no .git, so the sha fallback can never answer).
  def test_available_true_when_latest_release_tag_newer_than_installed
    rec = info_recorder(http_get: gh_tag('v9.9.9'), dashboard_repo: 'brocasm/citri-server')
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal true, entry[:available]
    assert_equal 'v9.9.9', entry[:latest]
    assert_in_delta 0.0, entry[:checked_at] - Time.now.to_f, 60
  end

  # Same/older release tag (leading 'v' stripped, numeric compare) → false.
  def test_available_false_when_latest_release_tag_not_newer
    %w[v0.1.0 0.0.1].each do |tag|
      rec = info_recorder(http_get: gh_tag(tag), dashboard_repo: 'brocasm/citri-server')
      assert_equal false, rec.snapshot[:info][:updates][:dashboard][:available], tag
    end
  end

  # Releases fetch raises → fall back to commit-sha vs local_head comparison.
  def test_release_failure_falls_back_to_commit_sha_comparison
    http = lambda do |url|
      raise Errno::ECONNREFUSED, 'down' if url.end_with?('/releases/latest')

      JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rec = info_recorder(http_get: http)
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
    rec = info_recorder(http_get: http)
    rec.define_singleton_method(:local_head) { |_kind| 'a' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal false, entry[:available]
    assert_equal 'a' * 40, entry[:latest]
  end

  def test_available_true_when_local_checkout_differs_from_remote
    http = ->(url) { url.end_with?('/releases/latest') ? raise('down') : JSON.generate([{ 'sha' => 'a' * 40 }]) }
    rec = info_recorder(http_get: http)
    rec.define_singleton_method(:local_head) { |_kind| 'c' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal true, entry[:available]
    assert_equal 'a' * 40, entry[:latest]
  end

  def test_available_false_when_local_checkout_matches_remote
    http = ->(url) { url.end_with?('/releases/latest') ? raise('down') : JSON.generate([{ 'sha' => 'a' * 40 }]) }
    rec = info_recorder(http_get: http)
    rec.define_singleton_method(:local_head) { |_kind| 'a' * 40 }
    entry = rec.snapshot[:info][:updates][:dashboard]
    assert_equal false, entry[:available]
  end

  def test_errors_and_unexpected_payloads_yield_nil_never_raise
    rec = info_recorder(http_get: ->(_url) { raise Errno::ECONNREFUSED, 'down' })
    assert_equal({ available: nil, latest: nil, checked_at: nil }, rec.snapshot[:info][:updates][:dashboard])

    bad = info_recorder(http_get: ->(_url) { JSON.generate({ 'message' => 'Not Found' }) })
    assert_equal({ available: nil, latest: nil, checked_at: nil }, bad.snapshot[:info][:updates][:dashboard])

    non_json = info_recorder(http_get: ->(_url) { '<html>' })
    assert_equal({ available: nil, latest: nil, checked_at: nil }, non_json.snapshot[:info][:updates][:dashboard])
  end

  # --- Shape ---

  def test_info_shape_with_injected_http_and_mode
    wall = FakeClock.new(1766419200.0)
    gh_calls = []
    rg_calls = []
    http = lambda do |url|
      gh_calls << url
      raise Errno::ECONNREFUSED, 'down' if url.end_with?('/releases/latest')

      JSON.generate([{ 'sha' => 'a' * 40 }])
    end
    rubygems = lambda do |url|
      rg_calls << url
      JSON.generate('version' => '0.2.1')
    end
    rec = info_recorder(wall_clock: -> { wall.call }, mode: 'development',
                        http_get: http, rubygems_http_get: rubygems,
                        dashboard_repo: 'brocasm/citri-server')
    rec.define_singleton_method(:installed_gem_version) { '0.2.0' }
    rec.define_singleton_method(:loaded_engine_gems) { [] }
    # Isolate from any real git checkout so the dashboard sha comparison
    # stays deterministic: local_head -> nil.
    rec.define_singleton_method(:local_head) { |_kind| nil }

    info = rec.snapshot[:info]
    assert_equal %i[backends citri_version dashboard_version mode updates].sort, info.keys.sort
    assert_equal 'development', info[:mode]
    assert_equal Citri::Dashboard::VERSION, info[:dashboard_version]
    assert_equal '0.2.0', info[:citri_version]
    assert_equal [], info[:backends]
    assert_equal %i[citri dashboard].sort, info[:updates].keys.sort
    assert_equal({ available: true, latest: '0.2.1', checked_at: 1766419200.0 }, info[:updates][:citri])
    assert_equal({ available: nil, latest: 'a' * 40, checked_at: 1766419200.0 }, info[:updates][:dashboard])
    assert_equal ['https://rubygems.org/api/v1/gems/citri.json'], rg_calls
    assert_equal ['https://api.github.com/repos/brocasm/citri-server/releases/latest',
                  'https://api.github.com/repos/brocasm/citri-server/commits?per_page=1'], gh_calls
  end

  def test_mode_defaults_to_production_and_injection_flows_through_middleware
    assert_equal 'production', info_recorder.snapshot[:info][:mode]
    mw = Citri::Dashboard::Middleware.new(build_recording_app, FakeEngine.new, mode: 'development',
                                          config_dir: false,
                                          rubygems_http_get: ->(_url) { raise Errno::ECONNREFUSED, 'down' },
                                          http_get: ->(_url) { JSON.generate([]) })
    assert_equal 'development', mw.recorder.snapshot[:info][:mode]
  end

  # --- Catalog → backends rows ---

  def test_catalog_backends_rows_sorted_with_active_and_updates
    wall = FakeClock.new(1766419200.0)
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_qwen4.ru'),
                 "MODELS = ['q1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
      File.write(File.join(root, 'config_muse.ru'),
                 "MODELS = ['m1']\nengine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(\n")
      rec = info_recorder(config_dir: root, wall_clock: -> { wall.call },
                          http_get: gh_tag('v0.1.0'),
                          rubygems_http_get: lambda { |url|
                            case url
                            when %r{/gems/citri\.json} then JSON.generate('version' => '0.2.0')
                            when %r{/gems/citri-museglimmer15-rx7900xtx\.json} then JSON.generate('version' => '0.4.1')
                            else JSON.generate('version' => '0.1.4')
                            end
                          })
      rec.define_singleton_method(:installed_gem_version) { '0.2.0' }
      rec.define_singleton_method(:find_spec) do |name|
        {
          'citri-museglimmer15-rx7900xtx' => SpecStub.new('0.4.1', ['lib/citri/engine/museglimmer15/rx7900xtx.rb']),
          'citri-qwen4-rx7900xtx' => SpecStub.new('0.1.4', ['lib/citri/engine/qwen4/rx7900xtx.rb'])
        }[name]
      end
      rec.define_singleton_method(:active_engine_gem) { 'citri-qwen4-rx7900xtx' }

      backends = rec.snapshot[:info][:backends]
      assert_equal [
        { name: 'muse', engine: 'MuseGlimmer15/RX7900XTX', gem: 'citri-museglimmer15-rx7900xtx',
          installed: '0.4.1', active: false,
          updates: { available: false, latest: '0.4.1', checked_at: 1766419200.0 } },
        { name: 'qwen4', engine: 'Qwen4/RX7900XTX', gem: 'citri-qwen4-rx7900xtx',
          installed: '0.1.4', active: true,
          updates: { available: false, latest: '0.1.4', checked_at: 1766419200.0 } }
      ], backends
    end
  end

  # --- Alias → gem resolution / validation ---

  def test_engine_gem_convention_and_files_validation
    rec = info_recorder
    rec.define_singleton_method(:find_spec) { |_name| nil }
    assert_equal 'citri-qwen4-rx7900xtx', rec.send(:engine_gem, 'Qwen4/RX7900XTX')
    assert_equal 'citri-museglimmer15-rx7900xtx', rec.send(:engine_gem, 'MuseGlimmer15/RX7900XTX')
    assert_nil rec.send(:engine_gem, nil)
    assert_nil rec.send(:engine_gem, '')

    accepted = info_recorder
    accepted.define_singleton_method(:find_spec) do |name|
      SpecStub.new('0.1.4', ['lib/citri/engine/qwen4/rx7900xtx.rb']) if name == 'citri-qwen4-rx7900xtx'
    end
    assert_equal 'citri-qwen4-rx7900xtx', accepted.send(:engine_gem, 'Qwen4/RX7900XTX')

    mismatched = info_recorder
    mismatched.define_singleton_method(:find_spec) { |_name| SpecStub.new('0.1.4', ['lib/other.rb']) }
    assert_nil mismatched.send(:engine_gem, 'Qwen4/RX7900XTX')
  end

  def test_unresolvable_and_absent_specs_keep_the_row
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_bad.ru'), "MODELS = ['b1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
      File.write(File.join(root, 'config_missing.ru'), "MODELS = ['m1']\nengine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(\n")
      File.write(File.join(root, 'config_noengine.ru'), "MODELS = ['n1']\n")
      rec = info_recorder(config_dir: root,
                          rubygems_http_get: ->(url) { url.include?('citri-muse') ? JSON.generate('version' => '0.5.0') : raise(Errno::ECONNREFUSED, url) })
      rec.define_singleton_method(:find_spec) do |name|
        SpecStub.new('0.1.4', ['lib/other.rb']) if name == 'citri-qwen4-rx7900xtx'
      end
      backends = rec.snapshot[:info][:backends]
      assert_equal %w[bad missing noengine], backends.map { |b| b[:name] }
      bad, missing, noengine = backends
      assert_equal({ name: 'bad', engine: 'Qwen4/RX7900XTX', gem: nil, installed: nil, active: false,
                     updates: { available: nil, latest: nil, checked_at: nil } }, bad)
      # Spec absent: candidate kept, installed nil, latest fetched, available nil.
      assert_equal 'citri-museglimmer15-rx7900xtx', missing[:gem]
      assert_nil missing[:installed]
      assert_nil missing[:updates][:available]
      assert_equal '0.5.0', missing[:updates][:latest]
      assert_kind_of Numeric, missing[:updates][:checked_at]
      assert_equal({ name: 'noengine', engine: nil, gem: nil, installed: nil, active: false,
                     updates: { available: nil, latest: nil, checked_at: nil } }, noengine)
    end
  end

  # --- Installed resolution ---

  def test_installed_version_prefers_loaded_spec_and_never_raises
    rec = info_recorder
    rec.define_singleton_method(:find_spec) { |_name| SpecStub.new('1.2.3', []) }
    assert_equal '1.2.3', rec.send(:installed_version, 'citri-qwen4-rx7900xtx')
    rec.define_singleton_method(:find_spec) { |_name| nil }
    assert_nil rec.send(:installed_version, 'citri-qwen4-rx7900xtx')
  end

  def test_find_spec_falls_back_to_find_by_name
    original = Gem::Specification.method(:find_by_name)
    Gem::Specification.define_singleton_method(:find_by_name) { |_name| SpecStub.new('2.0.0', []) }
    begin
      assert_equal '2.0.0', info_recorder.send(:find_spec, 'citri-not-loaded-xyz').version
    ensure
      Gem::Specification.define_singleton_method(:find_by_name, original)
    end
    assert_nil info_recorder.send(:find_spec, 'citri-not-loaded-xyz')
  end

  # --- Active detection ---

  def write_two_backend_dir(root, muse_models: "['m1']")
    File.write(File.join(root, 'config_qwen4.ru'),
               "MODELS = ['q1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
    File.write(File.join(root, 'config_muse.ru'),
               "MODELS = #{muse_models}\nengine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(\n")
  end

  def stub_both_specs(rec)
    rec.define_singleton_method(:find_spec) do |name|
      {
        'citri-museglimmer15-rx7900xtx' => SpecStub.new('0.4.1', ['lib/citri/engine/museglimmer15/rx7900xtx.rb']),
        'citri-qwen4-rx7900xtx' => SpecStub.new('0.1.4', ['lib/citri/engine/qwen4/rx7900xtx.rb'])
      }[name]
    end
  end

  def test_active_from_loaded_engine_gem
    Dir.mktmpdir do |root|
      write_two_backend_dir(root)
      rec = info_recorder(config_dir: root)
      stub_both_specs(rec)
      rec.define_singleton_method(:active_engine_gem) { 'citri-qwen4-rx7900xtx' }
      assert_equal %w[muse qwen4], rec.snapshot[:info][:backends].map { |b| b[:name] }
      assert_equal [false, true], rec.snapshot[:info][:backends].map { |b| b[:active] }
    end
  end

  def test_active_falls_back_to_model_id_match
    Dir.mktmpdir do |root|
      write_two_backend_dir(root, muse_models: "['MuseGlimmer15/RX7900XTX']")
      rec = Recorder.new(FakeEngine.new(model_id: 'MuseGlimmer15/RX7900XTX'), config_dir: root,
                         rubygems_http_get: ->(_url) { raise Errno::ECONNREFUSED, 'down' })
      stub_both_specs(rec)
      rec.define_singleton_method(:active_engine_gem) { nil }
      assert_equal [true, false], rec.snapshot[:info][:backends].map { |b| b[:active] }
    end
  end

  def test_no_determinable_active_backend
    Dir.mktmpdir do |root|
      write_two_backend_dir(root)
      rec = info_recorder(config_dir: root)
      stub_both_specs(rec)
      rec.define_singleton_method(:active_engine_gem) { nil }
      assert_equal [false, false], rec.snapshot[:info][:backends].map { |b| b[:active] }
    end
  end

  # --- Loaded-only fallback ---

  def test_loaded_only_fallback_and_empty
    rec = info_recorder(rubygems_http_get: rg_version('0.1.0'))
    rec.define_singleton_method(:loaded_engine_gems) { ['citri-test-x'] }
    rec.define_singleton_method(:installed_version) { |_gem| '0.1.0' }
    entry = rec.snapshot[:info][:backends]
    assert_equal 1, entry.size
    assert_equal({ name: 'test-x', engine: nil, gem: 'citri-test-x', installed: '0.1.0', active: true },
                 entry.first.reject { |k, _v| k == :updates })
    assert_equal false, entry.first[:updates][:available]
    assert_equal '0.1.0', entry.first[:updates][:latest]

    empty = info_recorder
    empty.define_singleton_method(:loaded_engine_gems) { [] }
    assert_equal [], empty.snapshot[:info][:backends]
  end

  # --- Config dir resolution ---

  def test_config_dir_used_and_nonexistent_falls_back
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_qwen4.ru'), "MODELS = ['q1']\n")
      rec = info_recorder(config_dir: root)
      rec.define_singleton_method(:loaded_engine_gems) { [] }
      assert_equal ['qwen4'], rec.snapshot[:info][:backends].map { |b| b[:name] }

      missing = info_recorder(config_dir: File.join(root, 'does-not-exist'))
      missing.define_singleton_method(:loaded_engine_gems) { [] }
      assert_equal [], missing.snapshot[:info][:backends]
    end
  end

  # config_dir: false must disable discovery even when Config.load would
  # resolve a real config dir containing config_*.ru files (tests must never
  # read productive conf).
  def test_config_dir_false_disables_discovery_despite_config_load
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_qwen4.ru'), "MODELS = ['q1']\n")
      orig_load = Citri::Dashboard::Config.method(:load)
      Citri::Dashboard::Config.define_singleton_method(:load) { |*_args| { 'CITRI_CONFIG_DIR' => root } }
      begin
        rec = info_recorder(config_dir: false)
        rec.define_singleton_method(:loaded_engine_gems) { [] }
        assert_equal [], rec.send(:build_info)[:backends]
      ensure
        Citri::Dashboard::Config.define_singleton_method(:load, &orig_load)
      end
    end
  end

  def test_duplicate_model_catalog_error_rescued
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_a.ru'), "MODELS = ['dup']\n")
      File.write(File.join(root, 'config_b.ru'), "MODELS = ['dup']\n")
      rec = info_recorder(config_dir: root)
      rec.define_singleton_method(:loaded_engine_gems) { [] }
      assert_equal [], rec.snapshot[:info][:backends]
    end
  end

  # --- RubyGems comparison ---

  def test_rubygems_comparison_cases
    wall = FakeClock.new(1766419200.0)
    latest = { 'citri' => '0.2.1', 'g-equal' => '0.1.4', 'g-older' => '0.1.0',
               'g-v' => 'v0.2.1', 'g-pre' => '0.3.0.pre', 'g-nilinst' => '9.9.9' }
    rec = info_recorder(wall_clock: -> { wall.call },
                        rubygems_http_get: lambda { |url|
                          JSON.generate('version' => latest.fetch(url[%r{/gems/([^.]+)\.json}, 1]))
                        })

    assert_equal({ available: true, latest: '0.2.1', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'citri', '0.2.0'))
    assert_equal({ available: false, latest: '0.1.4', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'g-equal', '0.1.4'))
    assert_equal({ available: false, latest: '0.1.0', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'g-older', '0.1.4'))
    assert_equal({ available: true, latest: 'v0.2.1', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'g-v', '0.2.0'))
    assert_equal({ available: nil, latest: '0.3.0.pre', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'g-pre', '0.2.0'))
    assert_equal({ available: nil, latest: '9.9.9', checked_at: 1766419200.0 },
                 rec.send(:rubygems_update_status, 'g-nilinst', nil))
  end

  def test_rubygems_failures_yield_all_nil_and_snapshot_survives
    assert_equal({ available: nil, latest: nil, checked_at: nil },
                 info_recorder.send(:rubygems_update_status, 'citri', '0.2.0'))
    assert_equal({ available: nil, latest: nil, checked_at: nil },
                 info_recorder(rubygems_http_get: ->(_url) { '<html>' }).send(:rubygems_update_status, 'citri', '0.2.0'))
    assert_equal({ available: nil, latest: nil, checked_at: nil },
                 info_recorder(rubygems_http_get: ->(_url) { JSON.generate({ 'message' => 'Not Found' }) })
                 .send(:rubygems_update_status, 'citri', '0.2.0'))
    assert_equal({ available: nil, latest: nil, checked_at: nil },
                 info_recorder(rubygems_http_get: ->(_url) { JSON.generate('version' => 123) })
                 .send(:rubygems_update_status, 'citri', '0.2.0'))

    rec = info_recorder(http_get: ->(_url) { raise Errno::ECONNREFUSED, 'down' })
    info = rec.snapshot[:info]
    assert_equal({ available: nil, latest: nil, checked_at: nil }, info[:updates][:citri])
  end

  # --- RubyGems TTL cache ---

  def test_rubygems_ttl_cache_per_gem_key
    wall = FakeClock.new(1000.0)
    fetches = Hash.new(0)
    rec = info_recorder(wall_clock: -> { wall.call },
                        http_get: gh_tag('v0.1.0'),
                        rubygems_http_get: lambda { |url|
                          fetches[url[%r{/gems/([^.]+)\.json}, 1]] += 1
                          JSON.generate('version' => '0.2.1')
                        })
    rec.define_singleton_method(:loaded_engine_gems) { [] }

    5.times { rec.snapshot[:info] }
    assert_equal 1, fetches['citri']

    wall.advance(Recorder::UPDATE_TTL_S - 1)
    5.times { rec.snapshot[:info] }
    assert_equal 1, fetches['citri']

    wall.advance(2)
    rec.snapshot[:info]
    assert_equal 2, fetches['citri']

    # Backend gem has an independent key from citri.
    rec.send(:rubygems_update_status, 'citri-qwen4-rx7900xtx', '0.1.0')
    rec.send(:rubygems_update_status, 'citri-qwen4-rx7900xtx', '0.1.0')
    assert_equal 1, fetches['citri-qwen4-rx7900xtx']
  end

  def test_dashboard_github_ttl_cache
    wall = FakeClock.new(1000.0)
    count = 0
    http = lambda do |_url|
      count += 1
      raise Errno::ECONNREFUSED, 'rate limited'
    end
    rec = info_recorder(wall_clock: -> { wall.call }, http_get: http)
    rec.define_singleton_method(:loaded_engine_gems) { [] }
    rec.define_singleton_method(:local_head) { |_kind| nil }

    5.times { rec.snapshot[:info] }
    assert_equal 2, count # one releases + one commits check for the dashboard

    wall.advance(Recorder::UPDATE_TTL_S - 1)
    5.times { rec.snapshot[:info] }
    assert_equal 2, count # still inside the TTL window

    wall.advance(2)
    rec.snapshot[:info]
    assert_equal 4, count # window expired: dashboard re-checked
  end

  # --- updates.citri via RubyGems ---

  def test_updates_citri_uses_rubygems
    rec = info_recorder(http_get: gh_tag('v0.1.0'), rubygems_http_get: rg_version('0.2.1'))
    rec.define_singleton_method(:installed_gem_version) { '0.2.0' }
    entry = rec.snapshot[:info][:updates][:citri]
    assert_equal true, entry[:available]
    assert_equal '0.2.1', entry[:latest]

    unknown = info_recorder(http_get: gh_tag('v0.1.0'), rubygems_http_get: rg_version('99.0.0'))
    unknown.define_singleton_method(:installed_gem_version) { nil }
    entry = unknown.snapshot[:info][:updates][:citri]
    assert_nil entry[:available]
    assert_equal '99.0.0', entry[:latest]
  end

  # --- github_get / rubygems_get allowlists ---

  def test_github_get_rejects_non_github_hosts
    rec = Recorder.new(FakeEngine.new)
    assert_raises(ArgumentError) { rec.send(:github_get, 'http://api.github.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://evil.example.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://api.github.com.evil.com/repos/x/y') }
    assert_raises(ArgumentError) { rec.send(:github_get, 'https://api.github.com/other/x/y') }
  end

  def test_rubygems_get_rejects_non_allowlisted_urls
    rec = Recorder.new(FakeEngine.new)
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'http://rubygems.org/api/v1/gems/citri.json') }
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'https://evil.example.com/api/v1/gems/citri.json') }
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'https://rubygems.org.evil.com/api/v1/gems/citri.json') }
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'https://rubygems.org/api/v1/versions/citri.json') }
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'https://rubygems.org/api/v1/gems/citri.json?x=1') }
    assert_raises(ArgumentError) { rec.send(:rubygems_get, 'https://rubygems.org/api/v1/gems/citri') }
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

  # A 301 is followed to the final https rubygems URL.
  def test_rubygems_get_follows_301_redirect_to_final_url
    final = 'https://rubygems.org/api/v1/gems/citri.json'
    seen = []
    queue = [redirect_response(final), ok_response(JSON.generate('version' => '0.2.0'))].dup
    seen_http = Object.new
    seen_http.define_singleton_method(:request) do |req|
      seen << req.uri.to_s
      queue.shift
    end
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(seen_http) }
    begin
      assert_equal JSON.generate('version' => '0.2.0'),
                   Recorder.new(FakeEngine.new).send(:rubygems_get, 'https://rubygems.org/api/v1/gems/citri.json')
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
    assert_equal ['https://rubygems.org/api/v1/gems/citri.json', final], seen
  end

  # A redirect to a non-rubygems host is rejected, not followed.
  def test_rubygems_get_rejects_redirect_to_non_rubygems_host
    queue = [redirect_response('https://evil.example.com/api/v1/gems/citri.json')].dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(ArgumentError) do
        Recorder.new(FakeEngine.new).send(:rubygems_get, 'https://rubygems.org/api/v1/gems/citri.json')
      end
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  # More than 3 redirects is refused rather than looped forever.
  def test_rubygems_get_refuses_redirect_loop_beyond_three_hops
    queue = Array.new(5) { redirect_response('https://rubygems.org/api/v1/gems/citri.json') }.dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) do
        Recorder.new(FakeEngine.new).send(:rubygems_get, 'https://rubygems.org/api/v1/gems/citri.json')
      end
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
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
