# frozen_string_literal: true

require 'ipaddr'
require 'json'
require 'rack'
require 'rack/files'
require_relative 'recorder'

module Citri
  module Dashboard
    # Rack middleware serving /metrics (JSON), /metrics/stream (SSE) and
    # /monitor* (static build) from a Citri engine recorder. Everything else
    # passes through to the inner app unchanged. The recorder is public
    # (`#recorder`); the middleware never blocks the observer: SSE writers only
    # wait on a ConditionVariable and serialize outside any shared lock.
    class Middleware
      DEFAULT_BUILD_ROOT = File.expand_path('build', __dir__)
      MIME_OVERRIDES = {
        '.webmanifest' => 'application/manifest+json',
        '.mjs' => 'application/javascript',
        '.wasm' => 'application/wasm'
      }.freeze
      FQDN_RE = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/i
      # Public accessor: the recorder is the single observe bridge; tests and
      # callers may read it, the engine only ever sees the registered block.
      attr_reader :recorder

      def initialize(app, engine, allowed_host: nil, build_root: DEFAULT_BUILD_ROOT, **recorder_options)
        # Exact Host authorities accepted beside the loopback default: a
        # comma-separated list of IP literals (IPv6 optionally bracketed) and
        # DNS FQDNs. Rejected early: wildcards, ports, CIDR, userinfo, scheme
        # and unspecified addresses are not routable Host authorities.
        if allowed_host
          value = allowed_host.to_s
          raise ArgumentError, "citri-dashboard: allowed_host must not be empty" if value.strip.empty?
          entries = value.split(',', -1)
          raise ArgumentError, "citri-dashboard: allowed_host has an empty entry (stray comma) in #{allowed_host.inspect}" if entries.any? { |entry| entry.strip.empty? }
          @allowed_hosts = entries.flat_map do |entry|
            raw = entry.strip
            ip = begin
                   raise IPAddr::InvalidAddressError if raw.include?('/') # CIDR is not a host authority
                   IPAddr.new(raw.delete_prefix('[').delete_suffix(']'))
                 rescue IPAddr::InvalidAddressError, ArgumentError
                   nil
                 end
            if ip
              raise ArgumentError, "citri-dashboard: allowed_host must be a specific address, not #{ip}" if ip.to_s == '0.0.0.0' || ip.to_s == '::'
              ip.ipv6? ? ["#{ip}", "[#{ip}]"] : ["#{ip}"]
            elsif raw.match?(FQDN_RE)
              [raw.downcase]
            else
              raise ArgumentError, "citri-dashboard: allowed_host entries must be an IP literal or a DNS name, got #{entry.inspect}"
            end
          end
        end
        @app = app
        @recorder = Recorder.new(engine, **recorder_options)
        @build_root = build_root
        @files = Rack::Files.new(build_root)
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

      # First SSE subscription: chain INT/TERM so Recorder#close wakes the SSE
      # bodies before WEBrick joins request threads. Trap blocks may not take
      # mutexes (ThreadError), so they only hand off to a thread; the thread
      # closes the recorder, then chains the previous handler.
      def install_shutdown_traps
        @trap_mutex.synchronize do
          return if @traps_installed

          @traps_installed = true
          install_chained_trap(:INT)
          install_chained_trap(:TERM)
        end
      end

      def install_chained_trap(sig)
        # The assignment completes before any signal can arrive, so the block
        # sees the previous handler; the trap block itself only spawns a thread
        # (mutexes raise ThreadError in trap context).
        previous = Signal.trap(sig) do
          Thread.new { shutdown_and_chain(sig, previous) }
        end
      end

      def shutdown_and_chain(sig, previous)
        @recorder.close
        if previous.respond_to?(:call)
          previous.call(sig)
        elsif %w[DEFAULT SYSTEM_DEFAULT].include?(previous.to_s) && sig == :INT
          Signal.trap(:INT, 'DEFAULT')
          Process.kill(:INT, Process.pid)
        elsif %w[DEFAULT SYSTEM_DEFAULT].include?(previous.to_s) && sig == :TERM
          # No callable prior handler: route through INT so rackup's INT
          # handler runs; if none exists, the DEFAULT INT path terminates.
          Process.kill(:INT, Process.pid)
        end
        # previous == 'IGNORE': leave it ignored.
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

      def monitor(env, path)
        target = path == '/monitor' || path == '/monitor/' ? '/index.html' : path['/monitor'.length..]
        decoded = Rack::Utils.unescape_path(target)
        segments = decoded.split('/')
        # Defense in depth over Rack::Files' own validation: never resolve
        # dot segments or dotfiles below the build root.
        return not_found if segments.any? { |segment| segment == '.' || segment == '..' || segment.start_with?('.') }
        return not_found unless contained_in_build_root?(decoded)

        status, headers, body = @files.call(env.merge('PATH_INFO' => target))
        return [status, headers, body] unless [200, 304].include?(status)

        headers = headers.dup
        headers['x-content-type-options'] = 'nosniff'
        if target.include?('/immutable/')
          headers['cache-control'] = 'public, max-age=31536000, immutable'
        else
          headers['cache-control'] = 'no-cache'
        end
        # Rack::Files answers OPTIONS with no content-type; never crash on nil.
        # 304 must stay header-free of content-type: Rack::Lint forbids it and
        # Rack::Files already returns [304, {}].
        unless status == 304
          mime = MIME_OVERRIDES[File.extname(target)] || headers['content-type'] || 'application/octet-stream'
          headers['content-type'] = mime.start_with?('text/html') ? "#{mime}; charset=utf-8" : mime
        end
        [status, headers, body]
      end

      # Symlink containment: resolve the decoded target and require it to stay
      # inside the realpath of the build root (audit F3).
      def contained_in_build_root?(decoded_path)
        root = File.realpath(@build_root)
        resolved = File.realpath(File.join(@build_root, decoded_path))
        resolved == root || resolved.start_with?("#{root}/")
      rescue Errno::ENOENT, Errno::ENOTDIR, ArgumentError # ArgumentError: decoded null bytes (audit F8)
        false
      end

      def not_found
        message = 'File not found'
        [404, { 'content-type' => 'text/plain' }, ["#{message}\n"]]
      end

      def parse_query(query_string)
        Rack::Utils.parse_nested_query(query_string)
      rescue StandardError
        {}
      end

      def loopback?(host)
        return true if /\Alocalhost\.?\z/i.match?(host)

        IPAddr.new(host).native.loopback?
      rescue IPAddr::InvalidAddressError
        false
      end

      # Same rule as Citri::Server.local_authority? (reimplemented locally, no
      # citri dependency): loopback name/IPv6 with an optional valid port, or —
      # when allowed_host was configured — exactly one of the configured
      # authorities (IP literal, IPv6 optionally bracketed, or FQDN; case
      # insensitive) with an optional valid port.
      def local_authority?(value)
        host = value.to_s.b
        return false if host.empty?

        match = /\A(?:([0-9.]+|localhost\.?)|\[([0-9a-f]*:[0-9a-f:.]*)\])(?::([0-9]{1,5}))?\z/i.match(host)
        return true if match && valid_port?(match.captures[2]) && loopback?(match.captures[0] || match.captures[1])
        return false if @allowed_hosts.nil?
        host = host.downcase
        return true if @allowed_hosts.include?(host)

        match = /\A(.*?):([0-9]{1,5})\z/.match(host)
        !match.nil? && match[2].to_i.between?(1, 65535) && @allowed_hosts.include?(match[1])
      end

      def valid_port?(port)
        port.nil? || port.to_i.between?(1, 65535)
      end
    end
  end
end
