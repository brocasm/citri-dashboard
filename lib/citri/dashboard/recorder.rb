# frozen_string_literal: true

module Citri
  module Dashboard
    # Stub for the TDD RED phase: exposes the public API shape with empty
    # values so every test runs and fails on assertions. Replaced by the
    # real implementation in the GREEN commit.
    class Recorder
      attr_reader :keepalive_interval, :min_interval, :max_subscribers,
                  :history_limit, :snapshot_limit

      def initialize(engine, history_limit: 500, snapshot_limit: 12, max_subscribers: 8,
                     keepalive_interval: 15.0, min_interval: 0.1,
                     monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     wall_clock: -> { Time.now.to_f })
        raise ArgumentError, 'engine must respond to #observe (citri >= 0.1.4 required)' unless engine.respond_to?(:observe)

        @history_limit = history_limit
        @snapshot_limit = snapshot_limit
        @max_subscribers = max_subscribers
        @keepalive_interval = keepalive_interval
        @min_interval = min_interval
        @monotonic_clock = monotonic_clock
        @wall_clock = wall_clock

        engine.observe { |event, fields| record(event, fields) }
      end

      def monotonic
        @monotonic_clock.call
      end

      def record(_event, _fields); end

      def snapshot(all_requests: false, limit: nil)
        { engine: {}, live: {}, requests: [], requests_kept: 0, totals: {},
          stats: {}, finish_counts: {}, time: 0.0 }
      end

      def version
        0
      end

      def wait(seen_version, timeout = nil)
        version
      end

      def reserve_subscriber; end

      def release_subscriber; end

      def subscriber_count
        0
      end

      def engine_info
        {}
      end
    end
  end
end
