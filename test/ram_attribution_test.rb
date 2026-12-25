# frozen_string_literal: true

require_relative 'test_helper'

# RAM tile attribution: `process_rss_kb` must describe the PARENT process
# (monolith: router + dashboard) and `engine_rss_kb` the Recorder's own
# process (engine child, spawned by the monolith). Both keys must always be
# present in `system`; nil means "unreadable", never a fabricated value.
class RamAttributionTest < Minitest::Test
  # The pre-fix bug: default rss_kb and the example .ru engine reader both
  # read the Recorder's own /proc/self/status, so both tiles showed the
  # engine's RSS. After the fix the default rss_kb reads the parent, so the
  # two values must differ (parent RSS is nil when PPID is 1/unreadable,
  # e.g. under `docker run`, which still proves it is not self RSS).
  def test_default_process_rss_is_not_engine_self_rss
    rec = Citri::Dashboard::Recorder.new(FakeEngine.new,
                                         engine_rss_reader: -> { File.read("/proc/#{Process.pid}/status") })
    system = rec.snapshot[:system]
    assert_kind_of Integer, system[:engine_rss_kb]
    assert_operator system[:engine_rss_kb], :>, 0
    refute_equal system[:process_rss_kb], system[:engine_rss_kb],
                 'Server RAM and Engine RAM must come from two distinct processes'
    assert system.key?(:engine_rss_kb)
    assert system.key?(:process_rss_kb)
  end

  # Deterministic, no live /proc race: under Docker PPID is container init
  # (RSS differs from self), and a parent fake proves the default reader
  # calls the parent, not self.
  def test_default_rss_kb_reads_parent_not_self
    rec = Citri::Dashboard::Recorder.new(FakeEngine.new)
    parent = rec.send(:parent_process_rss_kb)
    self_rss = rec.send(:self_process_rss_kb)
    skip 'no /proc in test environment' if self_rss.nil?
    if parent.nil?
      # PPID 1 / unreadable: must be nil, not self RSS.
      assert_nil rec.snapshot[:system][:process_rss_kb]
    else
      refute_equal self_rss, parent
    end
  end

  # Deterministic: injected fakes pin each tile to its own process value.
  def test_injected_rss_sources_land_on_the_right_keys
    rec = Citri::Dashboard::Recorder.new(FakeEngine.new, rss_kb: -> { 111 },
                                                 engine_rss_reader: -> { "VmRSS:     222 kB\n" })
    system = rec.snapshot[:system]
    assert_equal 111, system[:process_rss_kb]
    assert_equal 222, system[:engine_rss_kb]
  end

  # No engine_rss_reader configured: engine tile defaults to self RSS and
  # the key is present (not omitted) — deployed .ru files without a reader
  # must not render '—'.
  def test_engine_rss_defaults_to_self_when_no_reader_configured
    rec = Citri::Dashboard::Recorder.new(FakeEngine.new, rss_kb: -> { 42 })
    system = rec.snapshot[:system]
    assert system.key?(:engine_rss_kb)
    self_rss = rec.send(:self_process_rss_kb)
    skip 'no /proc in test environment' if self_rss.nil?
    # Live RSS drifts between two /proc reads; tolerate 2% / 512 KiB. A
    # parent-process value (nil under Docker, ~72 MiB in production) is far
    # outside this band, so the assertion still proves "self, not parent".
    assert_in_delta self_rss, system[:engine_rss_kb],
                    [512, (self_rss * 0.02).ceil].max
  end

  # parent_process_rss_kb: PPID 1 (reparented / direct rackup under init)
  # and vanished PIDs must yield nil, never a fabricated/self value.
  def test_parent_rss_nil_for_ppid_1_and_vanished_pid
    rec = Citri::Dashboard::Recorder.new(FakeEngine.new)
    assert_nil rec.send(:parent_process_rss_kb, 1)
    assert_nil rec.send(:parent_process_rss_kb, 999_999)
  end

  # pid_rss_kb parses VmRSS from a fake /proc/<pid>/status, falls back to
  # statm resident pages, and returns nil for missing files / zero VmRSS
  # (zombie) / absent VmRSS.
  def test_pid_rss_kb_parses_status_statm_and_nil_cases
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, '123'))
      File.write(File.join(dir, '123', 'status'), "Name: rackup\nVmRSS:     999 kB\n")
      assert_equal 999, Citri::Dashboard::Recorder.new(FakeEngine.new).send(:pid_rss_kb, 123, proc_root: dir)

      FileUtils.mkdir_p(File.join(dir, '456'))
      File.write(File.join(dir, '456', 'statm'), "1 42 0 0 0 0 0 0 0 0 0 0\n")
      assert_equal 42 * 4, Citri::Dashboard::Recorder.new(FakeEngine.new).send(:pid_rss_kb, 456, proc_root: dir)

      FileUtils.mkdir_p(File.join(dir, '789'))
      File.write(File.join(dir, '789', 'status'), "Name: zombie\nVmRSS:       0 kB\n")
      assert_nil Citri::Dashboard::Recorder.new(FakeEngine.new).send(:pid_rss_kb, 789, proc_root: dir)

      assert_nil Citri::Dashboard::Recorder.new(FakeEngine.new).send(:pid_rss_kb, 404, proc_root: dir)
    end
  end
end
