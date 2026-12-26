# frozen_string_literal: true

require_relative 'test_helper'
require 'digest'
require 'citri/dashboard/updater'

# info-update-release Task C: the Updater contract. Fully injected (http_get,
# install): no network, no host config, no real gem install.
class UpdaterTest < Minitest::Test
  include Citri::Dashboard

  BYTES = 'gem-bytes-payload'
  SHA = Digest::SHA256.hexdigest(BYTES)

  # Fake http_get answering metadata by gem name and .gem downloads by name.
  def fake_http(gems)
    calls = []
    http = lambda do |url, max_bytes: nil|
      calls << [url, max_bytes]
      return BYTES if url.end_with?('.gem')
      gem = url[%r{/api/v1/gems/([^.]+)\.json}, 1]
      meta = gems[gem]
      raise Errno::ECONNREFUSED, url if meta.nil? || meta == :raise
      return meta if meta.is_a?(String) # raw body passthrough (invalid JSON etc.)
      JSON.generate(meta)
    end
    [http, calls]
  end

  # Metadata + download stub for one gem at version 0.2.1.
  def ok_meta(version = '0.2.1', sha: SHA)
    { 'version' => version, 'sha' => sha }
  end

  def test_success_installs_verified_gem_and_removes_temp_dir
    gems = { 'citri-server' => ok_meta }
    http, calls = fake_http(gems)
    installed = []
    temp_dirs = []
    install = lambda do |path|
      installed << path
      temp_dirs << File.dirname(path)
      # The file exists, is owner-only, and holds the downloaded bytes.
      assert File.file?(path)
      assert_equal 0o600, File.stat(path).mode & 0o7777
      assert_equal BYTES, File.binread(path)
      [true, '']
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: http,
                         install: install).update

    assert_equal({ ok: true, installed: [{ gem: 'citri-server', version: '0.2.1' }] }, result)
    assert_equal 1, installed.size
    assert_equal ['https://rubygems.org/api/v1/gems/citri-server.json',
                  'https://rubygems.org/gems/citri-server-0.2.1.gem'], calls.map(&:first)
    refute Dir.exist?(temp_dirs.first), 'temp dir removed after update'
  end

  def test_metadata_failures_report_metadata_failed_without_installing
    bad_metas = {
      'g-404' => { 'message' => 'Not Found' },
      'g-raise' => :raise,
      'g-nonjson' => '<html>',
      'g-noversion' => { 'sha' => SHA },
      'g-nosha' => { 'version' => '0.2.1' },
      'g-shortsha' => { 'version' => '0.2.1', 'sha' => 'abc' },
      'g-badsha' => { 'version' => '0.2.1', 'sha' => 'z' * 64 },
      'g-badversion' => { 'version' => '../etc', 'sha' => SHA }
    }
    bad_metas.each_key do |gem|
      http, _calls = fake_http(gem => bad_metas[gem])
      install_calls = 0
      result = Updater.new(gems: [gem], config_dir: false,
                           http_get: ->(url, max_bytes: nil) { http.call(url, max_bytes: max_bytes) },
                           install: ->(_path) { install_calls += 1; [true, ''] }).update
      assert_equal false, result[:ok], gem
      assert_equal({ gem: gem, code: 'metadata_failed' }, result[:failed], gem)
      assert_equal 0, install_calls, "#{gem}: install must not be called"
      assert_equal [], result[:installed]
    end
  end

  def test_download_failure_and_oversize_report_download_failed
    http, _ = fake_http('citri-server' => ok_meta)
    # A download raise maps to download_failed; the 20 MiB cap itself is
    # enforced and covered by test_rubygems_raises_on_max_bytes_exceeded
    # (real RubyGems.get client).
    over = lambda do |_url, _max_bytes: nil|
      raise 'rubygems response too large'
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: ->(url, max_bytes: nil) { url.end_with?('.gem') ? over.call(url, max_bytes: max_bytes) : http.call(url, max_bytes: max_bytes) },
                         install: ->(_path) { [true, ''] }).update
    assert_equal({ gem: 'citri-server', code: 'download_failed' }, result[:failed])

    raisey = lambda do |url, _max_bytes: nil|
      raise Errno::ECONNRESET, url if url.end_with?('.gem')
      JSON.generate(ok_meta)
    end
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: raisey,
                         install: ->(_path) { [true, ''] }).update
    assert_equal({ gem: 'citri-server', code: 'download_failed' }, result[:failed])
  end

  def test_checksum_mismatch_reports_checksum_mismatch_without_installing
    http, _ = fake_http('citri-server' => ok_meta(sha: 'f' * 64))
    install_calls = 0
    result = Updater.new(gems: %w[citri-server], config_dir: false,
                         http_get: http,
                         install: ->(_path) { install_calls += 1; [true, ''] }).update
    assert_equal({ gem: 'citri-server', code: 'checksum_mismatch' }, result[:failed])
    assert_equal 0, install_calls
  end

  def test_install_failure_stops_before_further_gems
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    installs = []
    result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                         http_get: ->(url, max_bytes: nil) { url.end_with?('.gem') ? BYTES : http.call(url, max_bytes: max_bytes) },
                         install: lambda do |path|
                           installs << path
                           [false, 'permission denied']
                         end).update
    assert_equal false, result[:ok]
    assert_equal({ gem: 'citri-server', code: 'install_failed' }, result[:failed])
    assert_equal [], result[:installed]
    assert_equal 1, installs.size, 'no further gems attempted after the failure'
  end

  def test_gem_list_is_ordered_and_deduplicated
    order = []
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta,
                         'citri-qwen4-rx7900xtx' => ok_meta })
    Updater.new(gems: %w[citri-server citri citri-qwen4-rx7900xtx citri], config_dir: false,
                http_get: ->(url, max_bytes: nil) {
                  order << url[%r{/gems/([^.]+)\.}, 1] if url.end_with?('.json')
                  url.end_with?('.gem') ? BYTES : http.call(url, max_bytes: max_bytes)
                },
                install: ->(_path) { [true, ''] }).update
    assert_equal %w[citri-server citri citri-qwen4-rx7900xtx], order
  end

  def test_default_gems_without_config_dir_are_the_base_gems
    updater = Updater.new(config_dir: false)
    assert_equal %w[citri-server citri], updater.default_gems
  end

  # install raising (not returning [false, ...]) must be install_failed for
  # that gem, keep earlier installs, and not abort as metadata_failed.
  def test_install_raising_reports_install_failed_and_keeps_earlier_installs
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    calls = 0
    install = lambda do |_path|
      calls += 1
      raise RuntimeError, 'install exploded' if calls == 2
      [true, '']
    end
    result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                         http_get: http, install: install).update
    assert_equal false, result[:ok]
    assert_equal({ gem: 'citri', code: 'install_failed' }, result[:failed])
    assert_equal [{ gem: 'citri-server', version: '0.2.1' }], result[:installed]
    assert_equal 2, calls
  end

  # An exception escaping the per-gem inner rescue (here: Digest::SHA256
  # blowing up on the 2nd gem) must not discard earlier installs nor lose the
  # failing gem: the outer rescue returns the hoisted installed list and the
  # current gem, not gem: nil / installed: [] (review fix).
  def test_outer_rescue_keeps_partial_installs_and_failed_gem
    http, _ = fake_http({ 'citri-server' => ok_meta, 'citri' => ok_meta })
    install = ->(_path) { [true, ''] }
    original = Digest::SHA256.method(:hexdigest)
    calls = 0
    Digest::SHA256.define_singleton_method(:hexdigest) do |*args|
      calls += 1
      raise RuntimeError, 'checksum exploded' if calls == 2
      original.call(*args)
    end
    begin
      result = Updater.new(gems: %w[citri-server citri], config_dir: false,
                          http_get: http, install: install).update
    ensure
      Digest::SHA256.define_singleton_method(:hexdigest, original)
    end
    assert_equal false, result[:ok]
    assert_equal [{ gem: 'citri-server', version: '0.2.1' }], result[:installed]
    assert_equal({ gem: 'citri', code: 'metadata_failed' }, result[:failed])
  end

  # gem_install must not TERM a still-running process before the deadline:
  # a real `gem install` of a valid .gem (which takes >0.1 s) must succeed.
  def test_gem_install_completes_a_real_install_without_premature_term
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'citri-updater-test.gemspec'), <<~GEMSPEC)
        Gem::Specification.new do |s|
          s.name = 'citri-updater-test'
          s.version = '0.0.1'
          s.summary = 'updater test gem'
          s.authors = ['test']
          s.files = []
        end
      GEMSPEC
      Dir.chdir(dir) do
        system(RbConfig.ruby, '-S', 'gem', 'build', 'citri-updater-test.gemspec',
               out: File::NULL, err: File::NULL)
      end
      gem_file = File.join(dir, 'citri-updater-test-0.0.1.gem')
      assert File.file?(gem_file), 'test gem build failed'
      ok, err = Updater.new(config_dir: false).gem_install(gem_file)
      assert_equal true, ok, "gem_install failed: #{err}"
      assert_equal '', err
    end
  end

  def test_install_timeout_budget_covers_a_full_engine_build
    assert_operator Updater::INSTALL_TIMEOUT_S, :>=, 900,
                    'engine gems compile llama.cpp from source; 180 s killed them mid-build'
    assert_operator Citri::Dashboard::Server::UPDATE_TIMEOUT, :>=,
                    Updater::INSTALL_TIMEOUT_S * 4 + 60,
                    'UPDATE_TIMEOUT must outlive every gem install + fetch slack'
  end

  def test_default_gems_include_catalog_engine_gems
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'config_qwen4.ru'),
                 "MODELS = ['q1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
      File.write(File.join(root, 'config_noengine.ru'), "MODELS = ['n1']\n")
      conf = File.join(root, 'server.conf')
      File.write(conf, <<~CONF)
        CITRI_USER='u'
        CITRI_DIR='#{root}'
        CITRI_ALLOWED_HOST='127.0.0.1'
        CITRI_PUBLISHER_URL='http://127.0.0.1:8080'
        CITRI_SERVER_SOCKET='#{root}/control.sock'
        CITRI_SERVER_TOKEN_FILE='#{root}/token'
        CITRI_SERVER_AUDIT_LOG='#{root}/audit.jsonl'
        CITRI_CONFIG_DIR='#{root}'
      CONF
      updater = Updater.new(config_dir: conf)
      assert_equal %w[citri-server citri citri-qwen4-rx7900xtx], updater.default_gems
    end
  end

  # --- RubyGems client allowlist (delegated from Recorder in Task C) ---

  def test_rubygems_accepts_api_and_gem_paths
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/citri-server.json')
    RubyGems.validate_uri('https://rubygems.org/gems/citri-server-0.2.1.gem')
    # RubyGems permits uppercase gem names (review fix).
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/ZenTest.json')
    RubyGems.validate_uri('https://rubygems.org/gems/ZenTest-1.1.1.gem')
    RubyGems.validate_uri('https://rubygems.org/api/v1/gems/Citri-Server.json')
    RubyGems.validate_uri('https://rubygems.org/gems/Citri-Server-0.2.1.gem')
  end

  def test_rubygems_rejects_non_allowlisted_urls
    [
      'http://rubygems.org/api/v1/gems/citri.json',
      'https://evil.example.com/api/v1/gems/citri.json',
      'https://rubygems.org.evil.com/api/v1/gems/citri.json',
      'https://rubygems.org/api/v1/versions/citri.json',
      'https://rubygems.org/api/v1/gems/citri.json?x=1',
      'https://rubygems.org/api/v1/gems/citri',
      'https://rubygems.org/gems/citri-server.gem',          # no version
      'https://rubygems.org/gems/../etc.gem',                # traversal
    ].each do |url|
      assert_raises(ArgumentError, url) { RubyGems.validate_uri(url) }
    end
  end

  # --- RubyGems redirects / max_bytes (Net::HTTP.start stub, restored in ensure) ---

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

  def test_rubygems_follows_up_to_three_same_host_redirects
    final = 'https://rubygems.org/api/v1/gems/citri.json'
    queue = [redirect_response(final), ok_response(JSON.generate('version' => '0.2.0'))].dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_equal JSON.generate('version' => '0.2.0'),
                   RubyGems.get('https://rubygems.org/api/v1/gems/citri.json')
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_rejects_cross_host_redirect
    queue = [redirect_response('https://evil.example.com/api/v1/gems/citri.json')].dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(ArgumentError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json') }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_refuses_more_than_three_redirects
    queue = Array.new(5) { redirect_response('https://rubygems.org/api/v1/gems/citri.json') }.dup
    http_double = Object.new
    http_double.define_singleton_method(:request) { |_req| queue.shift }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json') }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end

  def test_rubygems_raises_on_max_bytes_exceeded
    body = 'x' * 100
    http_double = Object.new
    resp = Net::HTTPSuccess.allocate
    resp.define_singleton_method(:body) { body }
    http_double.define_singleton_method(:request) { |_req| resp }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*_args, &blk| blk.call(http_double) }
    begin
      assert_raises(RuntimeError) { RubyGems.get('https://rubygems.org/api/v1/gems/citri.json', max_bytes: 10) }
    ensure
      Net::HTTP.define_singleton_method(:start, original)
    end
  end
end
