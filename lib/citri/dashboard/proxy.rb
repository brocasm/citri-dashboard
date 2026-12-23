# frozen_string_literal: true

require 'socket'
require 'json'
require 'net/http'
require 'uri'
require_relative 'rack_support'
require_relative 'shutdown'

module Citri
  module Dashboard
    # Dashboard-side Rack app (Phase 2, 02-PLAN §3.3): serves /monitor* from the
    # committed static build and forwards /metrics and /metrics/stream to the
    # engine-side Publisher over HTTP. No engine, no Recorder — the dashboard
    # process survives engine stop/start. /control/* routes (§3.5, W4) talk to
    # the control daemon over a unix socket; the token is read per request and
    # never returned to the browser.
    class Proxy
      include RackSupport::HostGuard
      include RackSupport::StaticBuild
      include ShutdownTraps

      DEFAULT_BUILD_ROOT = RackSupport::StaticBuild::DEFAULT_BUILD_ROOT

      # Control route limits (02-PLAN §3.5): action bodies <= 1 KiB, daemon
      # reply wait <= 30 s, publisher probe memo 2 s.
      MAX_ACTION_BODY = 1024
      PROBE_MEMO_SECONDS = 2
      PROBE_CONNECT_TIMEOUT = 0.5

      # Daemon transport failure: connect, protocol or read-timeout problem.
      # The caller maps it to 503 {"error":"control daemon unavailable"}.
      class DaemonUnavailable < StandardError; end

      # Hop-by-hop response headers plus date/server (02-PLAN §3.3).
      STRIP_RESPONSE_HEADERS = %w[
        content-length transfer-encoding connection keep-alive
        proxy-authenticate proxy-authorization trailer te date server
      ].freeze

      def initialize(publisher_url:, build_root: DEFAULT_BUILD_ROOT, allowed_host: nil,
                     connect_timeout: 1, read_timeout: 30, action_timeout: 30,
                     http_factory: nil, socket_factory: nil, probe: nil,
                     control_socket: nil, token_file: nil)
        init_allowed_hosts(allowed_host)
        init_static_build(build_root)
        @control_socket = control_socket
        @token_file = token_file
        @action_timeout = action_timeout
        # Injectable so tests need no real daemon / publisher (§3.5, W4-T1).
        @socket_factory = socket_factory || ->(path) { UNIXSocket.new(path) }
        @probe = probe || lambda { |host, port|
          begin
            sock = Socket.tcp(host, port, connect_timeout: PROBE_CONNECT_TIMEOUT)
            sock.close
            true
          rescue StandardError
            false
          end
        }
        @probe_memo = nil
        @probe_at = nil
        @probe_mutex = Mutex.new
        begin
          uri = URI.parse(publisher_url.to_s)
        rescue URI::InvalidURIError
          raise ArgumentError, "citri-dashboard: CITRI_PUBLISHER_URL must be an http(s) URL, got #{publisher_url.inspect}"
        end
        unless uri.host && !uri.host.empty? && %w[http https].include?(uri.scheme)
          raise ArgumentError, "citri-dashboard: CITRI_PUBLISHER_URL must be an http(s) URL, got #{publisher_url.inspect}"
        end
        @upstream_host = uri.host
        @upstream_port = uri.port
        @upstream_path = uri.path
        @upstream_scheme = uri.scheme
        @use_ssl = uri.scheme == 'https'
        @connect_timeout = connect_timeout
        @read_timeout = read_timeout
        @http_factory = http_factory || lambda { |host, port|
          http = Net::HTTP.new(host, port)
          http.use_ssl = @use_ssl
          http.open_timeout = connect_timeout
          http.read_timeout = read_timeout
          http
        }
        @upstreams = []
        @upstream_mutex = Mutex.new
        @traps_installed = false
        @trap_mutex = Mutex.new
      end

      def call(env)
        path = env['PATH_INFO'].to_s

        # Host guard applies to every dashboard route, including unknown ones.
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

        return control_status(env) if path == '/control/status'
        return control_action(env) if path == '/control/action'

        return not_found_json unless route_for(path)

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

      # --- control routes (02-PLAN §3.5, W4-T1) ------------------------------
      # One request -> one daemon reply over the unix socket. The token is read
      # per request, sent only over the socket, and never returned/logged.

      def control_status(env)
        return method_not_allowed('GET') unless env['REQUEST_METHOD'].to_s == 'GET'
        return daemon_unavailable unless @control_socket

        reply = daemon_exchange({ 'action' => 'status', 'token' => read_control_token })
        return daemon_unavailable if reply.nil?

        unless reply['ok'] == true
          warn("citri-dashboard: control status daemon reply code=#{reply['code'].inspect}")
          return daemon_unavailable
        end

        reachable = publisher_reachable?
        payload = reply.merge('publisher_reachable' => reachable)
        json_response(200, payload, 'no-store')
      end

      def control_action(env)
        method = env['REQUEST_METHOD'].to_s
        return method_not_allowed('POST') unless method == 'POST'
        return forbidden unless origin_allowed?(env)
        return daemon_unavailable unless @control_socket

        content_type = env['CONTENT_TYPE'].to_s
        unless content_type.split(';', 2).first.to_s.strip.downcase == 'application/json'
          return json_response(415, { error: 'content-type must be application/json' }, 'no-store')
        end

        body = read_action_body(env['rack.input'])
        return json_response(413, { error: 'body too large' }, 'no-store') if body.nil?

        begin
          parsed = JSON.parse(body)
        rescue JSON::ParserError
          return json_response(400, { error: 'invalid JSON body' }, 'no-store')
        end
        unless parsed.is_a?(Hash) && parsed['action'].is_a?(String) && !parsed['action'].empty?
          return json_response(400, { error: 'body must be a JSON object with an action' }, 'no-store')
        end

        request = { 'action' => parsed['action'], 'token' => read_control_token }
        request['backend'] = parsed['backend'] if parsed['backend'].is_a?(String)
        request['confirm'] = parsed['confirm'] if !parsed['confirm'].nil?

        reply = daemon_exchange(request)
        return daemon_unavailable if reply.nil?
        map_action_reply(reply)
      end

      def method_not_allowed(allow)
        message = 'Method Not Allowed'
        return [405, { 'content-type' => 'text/plain', 'allow' => allow }, ["#{message}\n"]]
      end

      def daemon_unavailable
        json_response(503, { error: 'control daemon unavailable' }, 'no-store')
      end

      def forbidden
        json_response(403, { error: 'forbidden origin' }, 'no-store')
      end

      # Origin/Referer, when present, must pass the Host guard authority rule
      # (scheme://authority). Absent on same-origin/simple flows -> allowed.
      def origin_allowed?(env)
        %w[HTTP_ORIGIN HTTP_REFERER].all? do |key|
          value = env[key].to_s
          next true if value.empty?

          authority = value.sub(%r{\Ahttps?://}i, '').sub(%r{\A/.*\z}m, '')
          local_authority?(authority)
        end
      end

      def read_action_body(input)
        return nil unless input.respond_to?(:read)

        body = input.read(MAX_ACTION_BODY + 1).to_s
        body.bytesize > MAX_ACTION_BODY ? nil : body
      end

      # Token read per request (rotation-friendly); never logged, never echoed.
      def read_control_token
        return nil unless @token_file && File.file?(@token_file)

        File.read(@token_file).strip
      end

      # One request -> one line. 30 s read deadline (action_timeout). Any
      # socket/connect/protocol failure -> nil (caller maps to 503).
      def daemon_exchange(request)
        begin
          conn = @socket_factory.call(@control_socket)
          conn.write("#{JSON.generate(request)}\n")
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @action_timeout
          line = +''
          while !line.end_with?("\n")
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            break unless remaining > 0 && conn.wait_readable([remaining, 0.05].min)

            chunk = conn.readpartial(4096)
            raise DaemonUnavailable, 'daemon closed without a full reply' if chunk.nil?
            line << chunk
          end
          raise DaemonUnavailable, 'daemon reply timed out' unless line.end_with?("\n")

          reply = JSON.parse(line.chomp)
          reply.is_a?(Hash) ? reply : nil
        rescue DaemonUnavailable, SystemCallError, IOError, EOFError, JSON::ParserError
          nil
        ensure
          conn.close rescue nil
        end
      end

      # Daemon reply -> HTTP status (§3.5). bad_token is logged, never echoed.
      def map_action_reply(reply)
        return json_response(200, reply, 'no-store') if reply['ok'] == true

        code = reply['code'].to_s
        if reply.key?('code')
          payload = reply.merge('error' => code)
        else
          payload = { error: 'action failed' }.merge(
            reply.slice('action', 'backend', 'unit', 'exit_status', 'duration_ms')
          )
        end

        if code == 'bad_token'
          warn("citri-dashboard: control token rejected by daemon (code=bad_token)")
          return json_response(503, { error: 'control token rejected' }, 'no-store')
        end

        status = if code.start_with?('invalid_') then 400
                 elsif code == 'busy' then 409
                 elsif code == 'timeout' then 504
                 else 502
                 end
        json_response(status, payload, 'no-store')
      end

      # publisher_reachable: TCP probe to the publisher host:port, memoised 2 s.
      def publisher_reachable?
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @probe_mutex.synchronize do
          return @probe_memo if @probe_at && now - @probe_at < PROBE_MEMO_SECONDS

          result = begin
            @probe.call(@upstream_host, @upstream_port) ? true : false
          rescue StandardError
            false
          end
          @probe_memo = result
          @probe_at = now
          result
        end
      end

      # The shared chained traps close every tracked upstream connection.
      # Net::HTTP#finish stops the session and closes the socket.
      def shutdown_resource!
        conns = @upstream_mutex.synchronize { @upstreams.dup }
        conns.each do |http|
          http.finish if http.started?
        rescue StandardError
          nil
        end
      end

      def not_found_json
        [404,
         { 'content-type' => 'application/json; charset=utf-8',
           'cache-control' => 'no-store',
           'x-content-type-options' => 'nosniff' },
         [JSON.generate(error: 'not found')]]
      end

      def json_response(status, payload, cache_control)
        [status,
         { 'content-type' => 'application/json; charset=utf-8',
           'cache-control' => cache_control,
           'x-content-type-options' => 'nosniff' },
         [JSON.generate(payload)]]
      end

      def metrics(env)
        method = env['REQUEST_METHOD'].to_s
        unless %w[GET HEAD].include?(method)
          message = 'Method Not Allowed'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["#{message}\n"]]
        end

        query = env['QUERY_STRING'].to_s
        upstream_path = "#{@upstream_path}/metrics"
        upstream_path += "?#{query}" unless query.empty?

        begin
          http = build_http
          request = Net::HTTP::Get.new(upstream_path)
          response = http.request(request)
        rescue StandardError => e # connect refused/timeout/reset, invalid response, SSL...
          warn("citri-dashboard: /metrics upstream error: #{e.class}: #{e.message}")
          return json_response(503, { error: 'engine unavailable' }, 'no-store')
        end

        # Never relay an upstream error body: a 503 from the engine becomes the
        # single pinned {"error":"engine unavailable"} shape.
        return json_response(503, { error: 'engine unavailable' }, 'no-store') if response.code.to_i >= 500

        headers = {}
        response.each_header do |name, value|
          headers[name.downcase] = value unless STRIP_RESPONSE_HEADERS.include?(name.downcase)
        end
        headers['cache-control'] = 'no-store'
        headers['x-content-type-options'] = 'nosniff'

        body = method == 'HEAD' ? [] : [response.body.to_s]
        [response.code.to_i, headers, body]
      end

      def stream(env)
        unless env['REQUEST_METHOD'].to_s == 'GET'
          message = 'Method Not Allowed'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET' }, ["#{message}\n"]]
        end
        install_shutdown_traps
        # 200 + SSE headers immediately; the upstream connection is opened
        # inside the body. If it fails, the body writes nothing and closes —
        # EventSource fires error and retries (the /metrics poll gives the
        # offline signal).
        headers = { 'content-type' => 'text/event-stream',
                    'cache-control' => 'no-cache',
                    'x-accel-buffering' => 'no',
                    'x-content-type-options' => 'nosniff' }
        # Kernel.proc: a bare `proc` would bind self to this instance, and the
        # Rack server calls the body with its own receiver.
        body = Kernel.proc do |stream|
          http = nil
          begin
            http = build_http
            @upstream_mutex.synchronize { @upstreams << http }
            request = Net::HTTP::Get.new("#{@upstream_path}/metrics/stream")
            http.request(request) do |response|
              response.read_body do |chunk|
                stream.write(chunk)
                stream.flush if stream.respond_to?(:flush)
              end
            end
          rescue StandardError => e # connect refused/timeout/read timeout/reset...
            warn("citri-dashboard: /metrics/stream upstream error: #{e.class}: #{e.message}")
            nil # write nothing: EventSource retries
          ensure
            if http
              @upstream_mutex.synchronize { @upstreams.delete(http) }
              http.finish if http.started?
            end
            stream.close rescue nil
          end
        end
        [200, headers, body]
      end

      def build_http
        @http_factory.call(@upstream_host, @upstream_port)
      end
    end
  end
end
