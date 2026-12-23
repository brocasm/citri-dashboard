# frozen_string_literal: true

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
    # process survives engine stop/start. /control/* routes arrive in Wave 4.
    class Proxy
      include RackSupport::HostGuard
      include RackSupport::StaticBuild
      include ShutdownTraps

      DEFAULT_BUILD_ROOT = RackSupport::StaticBuild::DEFAULT_BUILD_ROOT

      # Hop-by-hop response headers plus date/server (02-PLAN §3.3).
      STRIP_RESPONSE_HEADERS = %w[
        content-length transfer-encoding connection keep-alive
        proxy-authenticate proxy-authorization trailer te date server
      ].freeze

      def initialize(publisher_url:, build_root: DEFAULT_BUILD_ROOT, allowed_host: nil,
                     connect_timeout: 1, read_timeout: 30, http_factory: nil,
                     control_socket: nil, token_file: nil)
        init_allowed_hosts(allowed_host)
        init_static_build(build_root)
        # Control params are accepted now (config_dashboard.ru passes them) and
        # used by the Wave 4 control routes.
        @control_socket = control_socket
        @token_file = token_file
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
        rescue StandardError # connect refused/timeout/reset, invalid response, SSL...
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
          rescue StandardError # connect refused/timeout/read timeout/reset...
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
