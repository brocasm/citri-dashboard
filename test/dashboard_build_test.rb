# frozen_string_literal: true

require_relative 'test_helper'
require 'citri/dashboard/middleware'

# Contract test for the built static dashboard (produced from frontend/ by the
# build recipe; not tracked in git) (Phase 2, 02-PLAN §2/§10).
# Runs in Docker ruby:3.3: `rake test`. Asserts the build tree invariant,
# build-output honesty, and serving through the real Phase-1 Middleware.
class DashboardBuildTest < Minitest::Test
  BUILD_ROOT = File.expand_path('../lib/citri/dashboard/build', __dir__)

  FORBIDDEN = ['cache_session', 'cache_cause', 'cache_key', 'conversation_id',
               'park #', 'cold_start', 'prefix_diverged', 'key_changed'].freeze

  def build_files
    Dir.glob(File.join(BUILD_ROOT, '**/*'), File::FNM_DOTMATCH).select { |f| File.file?(f) }
  end

  def read_build(rel)
    path = File.join(BUILD_ROOT, rel)
    assert File.file?(path), "expected #{rel} in committed build"
    File.read(path)
  end

  # --- tree + reference invariant (02-PLAN §2) ---

  def test_build_tree_exists_with_index_html
    assert File.directory?(BUILD_ROOT), 'lib/citri/dashboard/build must exist — build frontend/ first (see README Development)'
    assert File.file?(File.join(BUILD_ROOT, 'index.html'))
    refute_empty build_files, 'build tree must not be empty'
  end

  def test_every_monitor_asset_reference_resolves_inside_build_root
    html = read_build('index.html')
    refs = html.scan(%r{/monitor/[A-Za-z0-9_./-]+}).uniq
    refute_empty refs, 'index.html must reference /monitor/... assets'
    refs.each do |ref|
      rel = ref.delete_prefix('/monitor')
      rel = '/index.html' if rel.empty?
      assert File.file?(File.join(BUILD_ROOT, rel)), "#{ref} must resolve under build root"
    end
    # and every referenced immutable asset directory really exists
    assert Dir.glob(File.join(BUILD_ROOT, '_app/immutable/**/*')).any?
  end

  def test_no_other_path_scheme_emitted
    html = read_build('index.html')
    # Only root-absolute /monitor/... URLs; no protocol-relative or http(s) assets.
    assert_nil html.match(/(?:src|href)=["']\/\/[^"']*["']/), 'protocol-relative URLs forbidden'
    html.scan(/(?:src|href)=["'](https?:)?\/\/[^"']*["']/).each do |m|
      flunk "external URL emitted: #{m[0]}"
    end
  end

  # "No external resource loads" = no resource is FETCHED from outside. URLs
  # inside string literals (Svelte error-doc links like https://svelte.dev/e/…,
  # the Tailwind MIT-license comment) are not loads: verified by scanning for
  # actual fetch/XHR/import() of external URLs. Only allowed URL literal hit
  # anywhere is the http://www.w3.org/2000/svg namespace.
  def test_no_external_resource_loads_anywhere_in_build
    build_files.each do |path|
      content = File.read(path)
      next unless content.encoding == Encoding::UTF_8
      # Any fetch/XHR/dynamic import of an http(s) URL is a real external load.
      loads = content.scan(/(?:fetch|XMLHttpRequest|import)\s*\(\s*["'`]https?:\/\/[^"'`]+/)
      loads.each { |load| flunk "#{File.basename(path)} loads external resource: #{load}" }
      assert_nil content.match(/@import\s+url\(\s*["']?https?:/),
                 "#{File.basename(path)} has remote @import"
      # URL literals that are not the SVG namespace must only appear inside
      # string-literal contexts that are never fetched (error docs / license).
      content.scan(%r{https?://[^\s"'()<>`]+}).each do |url|
        next if url.start_with?('http://www.w3.org/2000/svg', 'http://www.w3.org/1999/xhtml',
                                 'http://www.w3.org/1999/xlink')
        next if url.start_with?('https://svelte.dev/e/', 'https://tailwindcss.com')
        flunk "#{File.basename(path)} contains unexpected external URL: #{url}"
      end
    end
  end

  def test_forbidden_field_names_absent
    build_files.each do |path|
      content = File.read(path)
      FORBIDDEN.each do |name|
        refute_includes content, name, "#{File.basename(path)} must not contain #{name}"
      end
    end
  end

  def test_header_text_present
    assert_includes read_build('index.html'), 'Citri Monitor'
  end

  # --- real Phase-1 Middleware serving (D-09..D-13) ---

  def setup
    @engine = FakeEngine.new(model_id: 'BuildTestModel', context_size: 8192)
    # DEFAULT_BUILD_ROOT was fixed at a19e227 and now resolves to
    # lib/citri/dashboard/build; the explicit build_root below matches the
    # default (same pattern as test/middleware_test.rb) so this suite is
    # pinned to the committed build tree.
    @middleware = Citri::Dashboard::Middleware.new(build_recording_app, @engine, build_root: BUILD_ROOT)
    @mock = Rack::MockRequest.new(@middleware)
  end

  def get(path, host: '127.0.0.1:9393')
    @mock.get(path, 'HTTP_HOST' => host)
  end

  def test_get_monitor_serves_index
    res = get('/monitor')
    assert_equal 200, res.status
    assert_includes res['content-type'], 'text/html'
    assert_includes res.body, 'Citri Monitor'
  end

  def test_get_monitor_slash_serves_index
    assert_equal 200, get('/monitor/').status
  end

  def test_get_first_immutable_asset_serves_with_immutable_cache_control
    asset = Dir.glob(File.join(BUILD_ROOT, '_app/immutable/**/*')).find { |f| File.file?(f) }
    rel = asset.delete_prefix(BUILD_ROOT)
    res = get("/monitor#{rel}")
    assert_equal 200, res.status
    assert_includes rel, '/immutable/'
    assert_equal 'public, max-age=31536000, immutable', res['cache-control']
    assert_equal 'nosniff', res['x-content-type-options']
  end

  def test_traversal_is_rejected
    assert_equal 404, get('/monitor/../Gemfile').status
    assert_equal 404, get('/monitor/..%2FGemfile').status
    assert_equal 404, get('/monitor/%2e%2e/Gemfile').status
  end

  # Rack::Lint forbids content-type on 304 responses; Rack::Files answers a
  # conditional request with [304, {}] and the middleware must not re-add it.
  def test_conditional_monitor_request_returns_304_without_content_type
    mtime = File.mtime(File.join(BUILD_ROOT, 'index.html'))
    res = @mock.get('/monitor', 'HTTP_HOST' => '127.0.0.1:9393',
                            'HTTP_IF_MODIFIED_SINCE' => mtime.httpdate)
    assert_equal 304, res.status
    refute_includes res.headers.keys, 'content-type', '304 must not carry content-type (Rack::Lint)'
  end

  def test_non_loopback_host_rejected
    res = get('/monitor', host: 'evil.example.com')
    assert_equal 400, res.status
  end

  def test_metrics_still_served_alongside_static_build
    res = get('/metrics')
    assert_equal 200, res.status
    payload = JSON.parse(res.body)
    assert_equal 'BuildTestModel', payload['engine']['model']
  end
end
