# frozen_string_literal: true

require 'open3'
require 'tmpdir'
require_relative 'test_helper'

# Phase 4 W2-T2: launcher guards. Guard paths only — every case exits before
# gem install / rackup (assumption A-7).
class LaunchersTest < Minitest::Test
  EXAMPLES_DIR = File.expand_path('../examples', __dir__)

  def setup
    @tmp = Dir.mktmpdir('citri-launcher-test')
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.directory?(@tmp)
  end

  def run_launcher(script, *args)
    Open3.capture3({ 'HOME' => @tmp }, 'bash', File.join(EXAMPLES_DIR, script), *args)
  end

  # Case 9: syntax of all three launchers.
  def test_launchers_pass_bash_syntax_check
    %w[run_citri.sh run_dashboard.sh run_control.sh].each do |script|
      _out, err, status = Open3.capture3('bash', '-n', File.join(EXAMPLES_DIR, script))
      assert_predicate status, :success?, "#{script} must pass bash -n (#{err})"
    end
  end

  # Case 10: no args -> exit 2, usage on stderr.
  def test_run_citri_without_args_exits_2_with_usage
    _out, err, status = run_launcher('run_citri.sh')
    assert_equal 2, status.exitstatus
    assert_match(/usage:/, err)
  end

  # Case 11: bogus mode -> exit 2, usage.
  def test_run_citri_with_bogus_mode_exits_2_with_usage
    _out, err, status = run_launcher('run_citri.sh', 'qwen4', 'bogus')
    assert_equal 2, status.exitstatus
    assert_match(/usage:/, err)
  end

  # Case 12: missing conf -> exit 1 naming install.conf + install remedy.
  def test_run_citri_with_missing_conf_exits_1_naming_install_conf
    _out, err, status = run_launcher('run_citri.sh', 'qwen4', 'production')
    assert_equal 1, status.exitstatus
    assert_match(/install\.conf/, err)
    assert_match(/citri-control install/, err)
  end

  # Case 13: conf with a foreign CITRI_DIR -> exit 1, re-run install remedy.
  def test_run_citri_with_foreign_citri_dir_exits_1_with_rerun_remedy
    conf_dir = File.join(@tmp, '.config', 'citri-control')
    FileUtils.mkdir_p(conf_dir)
    File.write(File.join(conf_dir, 'install.conf'),
               "CITRI_DIR='/somewhere/else'\n")
    _out, err, status = run_launcher('run_citri.sh', 'qwen4', 'production')
    assert_equal 1, status.exitstatus
    assert_match(/re-run citri-control install/, err)
  end

  # Case 14: dashboard launcher refuses without a conf.
  def test_run_dashboard_with_missing_conf_exits_1_naming_install_conf
    _out, err, status = run_launcher('run_dashboard.sh')
    assert_equal 1, status.exitstatus
    assert_match(/install\.conf/, err)
  end

  # W3-T3: run_dashboard.sh is a compatibility wrapper for the monolith —
  # it must NOT start a second public port (no `rackup ... 8082`).
  def test_run_dashboard_is_a_compat_wrapper_without_second_port
    body = File.read(File.join(EXAMPLES_DIR, 'run_dashboard.sh'))
    refute_match(/8082/, body, 'run_dashboard.sh must not open a second public port')
    refute_match(/rackup/, body, 'run_dashboard.sh must exec the monolith, not rackup')
    assert_match(/citri-control serve/, body)
  end
end