# frozen_string_literal: true

require 'test_helper'
require 'citri/router'

# W2-T1: Supervisor state machine with injected spawner/prober. No real child.
class RouterSupervisorTest < Minitest::Test
  CATALOG = {
    'qwen4' => { ru: '/tmp/config_qwen4.ru', models: ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] },
    'muse' => { ru: '/tmp/config_muse.ru', models: ['Muse 7B', 'muse-7b'] }
  }.freeze

  # Deterministic monotonic clock: every call advances by `step` seconds.
  class Clock
    def initialize(step: 1.0, now: 0.0)
      @step = step
      @now = now
    end

    def call
      current = @now
      @now += @step
      current
    end
  end

  # Child stand-in: pid + recorded signals; `alive` flips to false on TERM.
  class FakeChild
    attr_reader :pid, :signals
    attr_accessor :alive, :ignore_term

    def initialize(pid, alive: true)
      @pid = pid
      @alive = alive
      @signals = []
      @ignore_term = false
    end

    def kill(sig)
      @signals << sig
      @alive = false if sig == 'KILL' || (sig == 'TERM' && !@ignore_term)
      true
    rescue Errno::ESRCH
      false
    end
  end

  def setup
    @clock = Clock.new
    @children = {}
    @next_pid = 1000
    @child_alive = true
    @spawns = []
    @log_io = StringIO.new(sync: false)
    # Each backend gets its own log io (like a per-backend log file): the
    # supervisor's tail reads never consume the test's copy.
    @logs = { 'qwen4' => StringIO.new(sync: false), 'muse' => StringIO.new(sync: false) }
    @supervisor = Citri::Router::Supervisor.new(
      catalog: CATALOG,
      spawn: ->(_argv, _io) {
        pid = (@next_pid += 1)
        @spawns << { argv: _argv }
        @children[pid] = FakeChild.new(pid, alive: @child_alive)
        pid
      },
      kill: ->(pid, sig) { @children[pid]&.kill(sig) },
      reap: ->(pid) { @children[pid]&.alive == false },
      log_io: ->(_backend) { @logs.fetch(_backend) },
      sleep: ->(_seconds) { nil },
      clock: @clock,
      watch: false
    )
    # Readiness default: prober succeeds on its 2nd poll (1 failed poll before).
    @prober_polls = 0
    @prober_ok = true
    @supervisor.prober = lambda { |_port|
      @prober_polls += 1
      @prober_ok && @prober_polls >= 2
    }
  end

  def teardown
    @supervisor.shutdown!
  end

  def wait_starting(backend)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    loop do
      return if @supervisor.status(backend) && @supervisor.status(backend)[:state] == 'starting'

      raise 'never reached starting state' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  def test_start_becomes_ready_when_prober_succeeds
    res = @supervisor.start('qwen4')
    assert_equal true, res[:ok]
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
    assert_equal 2, @prober_polls # one failed poll, then success
  end

  def test_start_with_immediate_death_is_engine_exited_with_log_tail
    @child_alive = false # child dead at the first readiness check (death wins)
    @logs['qwen4'].write("abort: model not found: /tmp/missing.gguf\n")
    res = @supervisor.start('qwen4')
    assert_equal false, res[:ok]
    st = @supervisor.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'engine_exited', st[:code]
    assert_includes st[:log_tail], 'model not found'
  end

  def test_live_child_that_never_accepts_times_out_child_killed_port_not_reused
    @prober_ok = false
    reserved = [4001, 4002]
    @supervisor.reserve = -> { reserved.shift }
    # Hold 4001 for the whole test: the timed-out port must not be reused.
    held = TCPServer.new('127.0.0.1', reserved.first)
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'timeout', res[:code]
    assert_equal 4001, res[:port]
    st = @supervisor.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'timeout', st[:code]
    assert_includes @children[res[:pid]].signals, 'TERM' # child killed on timeout
    # Next start reserves a different port: the timed-out one is not reused.
    @supervisor.start('qwen4', deadline: 1)
    assert_equal 4002, @supervisor.status('qwen4')[:port]
  ensure
    held&.close
  end

  def test_status_returns_a_copy
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    st[:state] = 'corrupted'
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
  end

  # HF15: the ready transition stamps started_at (clock injected); uptime is
  # derived by consumers, the supervisor only records the timestamp.
  def test_ready_transition_stamps_started_at
    @supervisor.start('qwen4')
    started_at = @supervisor.status('qwen4')[:started_at]
    assert_kind_of Numeric, started_at, 'ready engines carry started_at (uptime anchor)'
  end

  def test_count_request_increments_per_backend_and_survives_restart
    @supervisor.start('qwen4')
    @supervisor.count_request('qwen4')
    @supervisor.count_request('qwen4')
    assert_equal 2, @supervisor.status('qwen4')[:requests]
    @supervisor.start('muse')
    @supervisor.count_request('muse')
    assert_equal 1, @supervisor.status('muse')[:requests]
    assert_equal 2, @supervisor.status('qwen4')[:requests]
  end

  def test_stop_sends_term_to_child_pid_and_marks_stopped
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    res = @supervisor.stop('qwen4')
    assert_equal true, res[:ok]
    assert_includes @children[st[:pid]].signals, 'TERM'
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  # A dying engine can hold its GPU memory for tens of seconds past TERM;
  # stop must not report done (switch would boot the next engine into a
  # full GPU) before the child is really gone. TERM -> wait -> KILL.
  def test_stop_escalates_to_kill_when_child_ignores_term
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    @children[st[:pid]].ignore_term = true
    res = @supervisor.stop('qwen4')
    assert_equal true, res[:ok]
    child = @children[st[:pid]]
    assert_equal %w[TERM KILL], child.signals
    assert_equal false, child.alive
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  def test_switch_stops_active_before_starting_target
    @supervisor.start('qwen4')
    q = @supervisor.status('qwen4')
    res = @supervisor.switch('muse')
    assert_equal true, res[:ok]
    assert_includes @children[q[:pid]].signals, 'TERM'
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  # The muse 0.3.2 boot aborts when the sibling's VRAM is still held; the
  # switch must not start the target until the lingering child is dead.
  def test_switch_escalates_kill_on_lingering_engine_before_starting_target
    @supervisor.start('qwen4')
    q = @supervisor.status('qwen4')
    @children[q[:pid]].ignore_term = true
    res = @supervisor.switch('muse')
    assert_equal true, res[:ok]
    assert_equal %w[TERM KILL], @children[q[:pid]].signals
    assert_equal false, @children[q[:pid]].alive
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  def test_concurrent_start_while_starting_is_busy
    gate = Queue.new
    @supervisor.prober = ->(_port) { gate.pop; true }
    thread = Thread.new { @supervisor.start('qwen4') }
    wait_starting('qwen4')
    res = @supervisor.start('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'busy', res[:code]
    gate.push(true)
    thread.join
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
  end

  def test_three_spawn_eaddrinuse_failures_give_port_exhausted
    reserved = [4001, 4002, 4003]
    @supervisor.reserve = -> { reserved.shift }
    # The child dies at its own bind (EADDRINUSE): the spawn raises.
    @supervisor.spawn = lambda do |_argv, _io|
      raise Errno::EADDRINUSE
    end
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'port_exhausted', res[:code]
    assert_empty reserved # three reserve calls consumed (4001..4003)
  end

  def test_restart_caps_at_three_attempts_with_backoff
    @prober_ok = false
    backoffs = []
    # Fake sleep: records the backoff schedule without waiting (P5-D13: 2/5/10 s).
    @supervisor.sleep = ->(seconds) { backoffs << seconds }
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'timeout', res[:code]
    # Attempts 2 and 3 run (backoff 2 s then 5 s), then the cap refuses.
    r1 = @supervisor.restart('qwen4', deadline: 1)
    assert_equal false, r1[:ok]
    assert_equal 'timeout', r1[:code]
    r2 = @supervisor.restart('qwen4', deadline: 1)
    assert_equal false, r2[:ok]
    assert_equal 'timeout', r2[:code]
    r3 = @supervisor.restart('qwen4')
    assert_equal false, r3[:ok]
    assert_equal 'timeout', r3[:code] # attempt 3 still runs (attempts == 3)
    r4 = @supervisor.restart('qwen4')
    assert_equal false, r4[:ok]
    assert_equal 'restart_limit', r4[:code] # cap reached: refused
    assert_equal [2, 5, 10], backoffs.select { |s| s.is_a?(Integer) } # P5-D13 schedule (poll sleeps are 0.5)
    assert_equal 3, @supervisor.status('qwen4')[:attempts]
  end

  def test_restart_refused_when_log_tail_matches_model_not_found
    @prober_ok = false
    @supervisor.start('qwen4', deadline: 1) # timeout failure
    @logs['qwen4'].write("abort: model not found: /tmp/x.gguf\n")
    res = @supervisor.restart('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'restart_refused', res[:code]
    assert_equal 1, @spawns.size # no new spawn happened
  end

  def test_shutdown_terminates_every_live_child
    @supervisor.start('qwen4')
    @supervisor.start('muse')
    @supervisor.shutdown!
    @children.each_value do |child|
      assert_includes child.signals, 'TERM'
    end
  end

  def test_unknown_backend_returns_invalid_backend
    res = @supervisor.start('nope')
    assert_equal false, res[:ok]
    assert_equal 'invalid_backend', res[:code]
  end
  # W3-T3: autoup! starts the listed backends in order; an unknown name warns
  # and is skipped (never a boot failure).
  def test_autoup_starts_listed_backends_in_order_and_skips_unknown
    # Logger stand-in: the daemon's stderr is a StringIO (no public #warn),
    # so autoup! goes through Kernel.warn by default and takes `logger:` here.
    warnings = []
    logger = Object.new
    logger.define_singleton_method(:warn) { |msg| warnings << msg }
    @supervisor.autoup!(['bogus', 'qwen4', 'muse'], logger: logger)
    assert_equal ['/tmp/config_qwen4.ru', '/tmp/config_muse.ru'],
                 @spawns.map { |s| s[:argv].find { |a| a.start_with?('/tmp/config_') } }
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 1, warnings.size
    assert_match(/bogus/, warnings.first)
  end
end
