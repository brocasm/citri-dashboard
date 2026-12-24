# frozen_string_literal: true

require_relative 'test_helper'

# Phase 4 W2-T3: the phase regression gate — configuration must never come back
# through the process environment.
class NoEnvTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  TEMPLATE_DIR = File.join(ROOT, 'lib', 'citri', 'dashboard', 'templates')

  def test_examples_have_no_env_reads
    Dir[File.join(ROOT, 'examples', '*.{ru,sh}')].each do |path|
      hits = File.readlines(path).each_with_index.filter_map do |line, i|
        [i + 1, line.chomp] if line.match?(/ENV\[/) || line.match?(/ENV\.fetch/)
      end
      assert_empty hits, "no ENV[ / ENV.fetch allowed in #{path}: #{hits.inspect}"
    end
  end

  def test_lib_env_reads_are_allowlisted_to_sudo_user_and_user_in_control_rb
    violations = []
    Dir[File.join(ROOT, 'lib', '**', '*.rb')].each do |path|
      allowed_file = File.basename(path) == 'control.rb'
      File.readlines(path).each_with_index do |line, i|
        next unless line.match?(/ENV\[/) || line.match?(/ENV\.fetch/)
        # Exact-line allowlist: only the SUDO_USER/USER lines of control.rb.
        next if allowed_file && line.match?(/ENV\[['"](?:SUDO_USER|USER)['"]\]/)
        violations << "#{path}:#{i + 1}: #{line.chomp}"
      end
    end
    assert_empty violations,
                 "ENV reads allowed only for SUDO_USER/USER in control.rb: #{violations.inspect}"
  end

  def test_unit_templates_have_no_environment_lines
    Dir[File.join(TEMPLATE_DIR, '*.service')].each do |path|
      hits = File.readlines(path).each_with_index.filter_map do |line, i|
        # P5 hotfix 4/6: GEM_HOME is rubygems bootstrap for a user-local gem
        # install, not application configuration — the app still reads nothing
        # from ENV. Allowlisted by exact prefix; GEM_PATH must not come back
        # (hotfix 6: it hid the system rake an engine gem needs).
        next if line.match?(/^Environment=GEM_HOME=/)
        [i + 1, line.chomp] if line.match?(/^Environment=/)
      end
      assert_empty hits, "no Environment= lines allowed in #{path}: #{hits.inspect}"
    end
  end
end