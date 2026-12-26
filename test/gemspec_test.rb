# frozen_string_literal: true

require_relative 'test_helper'

# Hard gate: `gem build` must refuse a dashboard build without index.html,
# instead of shipping a gem whose /monitor serves 404. Hermetic: no network,
# no real gem build; the gemspec is loaded in-process and the build tree is
# stubbed per case.
class GemspecGateTest < Minitest::Test
  GEMSPEC = File.expand_path('../citri-server.gemspec', __dir__)
  BUILD_INDEX = File.join(__dir__, '../lib/citri/dashboard/build/index.html')

  # Load the gemspec in-process with Dir['lib/**/*'] answered from `entries`
  # (paths relative to lib/citri/dashboard/build) and File.file? stubbed so
  # the case does not depend on the repo's real build tree.
  def load_gemspec(entries)
    Dir.stub(:[], lambda { |pattern, *|
      pattern == 'lib/**/*' ? entries.map { |e| "lib/citri/dashboard/build/#{e}" } : []
    }) do
      File.stub(:file?, lambda { |path|
        entries.include?(path.delete_prefix('lib/citri/dashboard/build/'))
      }) do
        Object.instance_eval(File.read(GEMSPEC), GEMSPEC)
      end
    end
  end

  def test_gemspec_rejects_build_without_index_html
    error = assert_raises(RuntimeError) do
      load_gemspec(['_app/entry/x.js', 'login.html'])
    end
    assert_match(/index\.html/, error.message)
  end

  def test_gemspec_accepts_build_with_index_html
    spec = load_gemspec(['index.html', '_app/entry/x.js', 'login.html'])
    assert_includes spec.files, 'lib/citri/dashboard/build/index.html'
  end
end