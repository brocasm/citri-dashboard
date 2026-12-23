# frozen_string_literal: true

require 'json'
require 'rack'
require_relative 'recorder'
require_relative 'rack_support'
require_relative 'shutdown'

module Citri
  module Dashboard
    # Rack middleware serving /metrics (JSON), /metrics/stream (SSE) and
    # /monitor* (static build) from a Citri engine recorder. Everything else
    # passes through to the inner app unchanged. The recorder is public
    # (`#recorder`); the middleware never blocks the observer: SSE writers only
    # wait on a ConditionVariable and serialize outside any shared lock.
    class Middleware
      include RackSupport::HostGuard
      include RackSupport::StaticBuild
      include ShutdownTraps

      DEFAULT_BUILD_ROOT = RackSupport::StaticBuild::DEFAULT_BUILD_ROOT
      # Public accessor: the recorder is the single observe bridge; tests and
      # callers may read it, the engine only ever sees the registered block.
      attr_reader :recorder

      def initialize(app, engine, allowed_host: nil, build_root: DEFAULT_BUILD_ROOT, **recorder_options)
        init_allowed_hosts(allowed_host)
        @app = app
        @recorder = Recorder.new(engine, **recorder_options)
        init_static_build(build_root)
        @traps_installed = false
        @trap_mutex = Mutex.new
      end

      def call(env)
        path = env['PATH_INFO'].to_s
        return @app.call(env) unless route_for(path)

        unless local_authority?(env['HTTP_HOST'])
          message = if @allowed_hosts
                    'citri-dashboard: requests to this endpoint are only served on the loopback or ' \
                    "#{@allowed_hosts.uniq.join(', ')} Host (optional port)"
                  else
                    'citri-dashboard: requests to this endpoint are only served on a loopback Host ' \
                      '(e.g. "http://127.0.0.1" or "http://localhost")'
                  end
          return [400, { 'content-type' => 'text/plain' }, ["#{message}\n"]]
        end

        case path
        when '/metrics' then metrics(env)
        when '/metrics/stream' then stream(env)
        else monitor(env, path)
        end
      end

      private

      def route_for(path)
        path == '/metrics' || path == '/metrics/stream' ||
          path == '/monitor' || path == '/monitor/' || path.start_with?('/monitor/')
      end

      # The shared chained traps close this middleware's recorder.
      def shutdown_resource!
        @recorder.close
      end

      def json_response(status, payload, cache_control)
        [
          status,
          { 'content-type' => 'application/json; charset=utf-8',
            'cache-control' => cache_control,
            'x-content-type-options' => 'nosniff' },
          [JSON.generate(payload)]
        ]
      end

      def metrics(env)
        method = env['REQUEST_METHOD'].to_s
        unless %w[GET HEAD].include?(method)
          message = 'Method Not Allowed'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["#{message}\n"]]
        end

        query = parse_query(env['QUERY_STRING'].to_s)
        all_requests = query['all_requests'] == 'true'
        limit = query['limit']
        limit = limit.to_i if limit.is_a?(String) && limit.match?(/\A[+-]?\d+\z/)
        payload = @recorder.snapshot(all_requests: all_requests, limit: limit)
        headers = { 'content-type' => 'application/json; charset=utf-8',
                    'cache-control' => 'no-store',
                    'x-content-type-options' => 'nosniff' }
        method == 'HEAD' ? [200, headers, []] : [200, headers, [JSON.generate(payload)]]
      end

      def stream(env)
        unless env['REQUEST_METHOD'].to_s == 'GET'
          message = 'Method Not Allowed'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET' }, ["#{message}\n"]]
        end
        unless @recorder.reserve_subscriber
          return json_response(503, { error: 'too many subscribers' }, 'no-store')
        end
        install_shutdown_traps
        recorder = @recorder
        keepalive = recorder.keepalive_interval
        min_interval = recorder.min_interval
        # Wait at most this long per iteration: short enough to retry a
        # coalesced snapshot after min_interval and to fire keepalive in time.
        wait_timeout = [min_interval, keepalive].min
        headers = { 'content-type' => 'text/event-stream',
                    'cache-control' => 'no-cache',
                    'x-accel-buffering' => 'no',
                    'x-content-type-options' => 'nosniff' }
        # Kernel.proc: a bare `proc` here would bind `self` to this instance,
        # and the Rack server calls the body with its own receiver.
        body = Kernel.proc do |stream|
          seen = recorder.version
          last_write = recorder.monotonic
          write_frame = lambda do |frame|
            stream.write(frame)
            stream.flush if stream.respond_to?(:flush)
            last_write = recorder.monotonic
          end
          unless recorder.closing?
            write_frame.call("retry: 2000\n\n")
            write_frame.call("event: snapshot\ndata: #{JSON.generate(recorder.snapshot)}\n\n")
          end
          loop do
            break if recorder.closing?
            current = recorder.version
            now = recorder.monotonic
            if current != seen && now >= last_write + min_interval
              # Coalesced: one frame per change, latest state only, <= 10 Hz.
              write_frame.call("event: snapshot\ndata: #{JSON.generate(recorder.snapshot)}\n\n")
              seen = current
            elsif now - last_write >= keepalive
              write_frame.call(": keepalive\n\n")
            else
              # No change yet: wait for one (or for the timeout, so a pending
              # change is retried once the throttle allows it).
              recorder.wait(current, wait_timeout)
            end
          end
        rescue Errno::EPIPE, Errno::ECONNRESET, IOError # client gone; end quietly
        ensure
          stream.close rescue nil
          recorder.release_subscriber
        end
        [200, headers, body]
      end

      def parse_query(query_string)
        Rack::Utils.parse_nested_query(query_string)
      rescue StandardError
        {}
      end
    end
  end
end