# frozen_string_literal: true

require 'json'
require 'net/http'
require_relative '../dashboard/proxy'

module Citri
  module Router
    # Engine-side HTTP relay (Phase 5, W2-T2): the proxy.rb streaming pattern
    # parameterised by (port, path, method, headers, body). Two timeouts per
    # research R-4: open 5 s; stream read 60 s, buffered read 600 s (a large
    # completion may legitimately take minutes). Hop-by-hop headers stripped,
    # content-length NEVER computed (streaming bodies are chunked), plus
    # x-accel-buffering: no. Client EPIPE closes the upstream without raising.
    class Forwarder
      STRIP_RESPONSE_HEADERS = Citri::Dashboard::Proxy::STRIP_RESPONSE_HEADERS
      OPEN_TIMEOUT = 5
      STREAM_READ_TIMEOUT = 60
      BUFFERED_READ_TIMEOUT = 600

      def initialize(http_factory: nil)
        # Injectable so tests need no real engine (proxy_test pattern).
        @http_factory = http_factory || lambda { |host, port, open_timeout:, read_timeout:|
          http = Net::HTTP.new(host, port)
          http.open_timeout = open_timeout
          http.read_timeout = read_timeout
          http
        }
      end

      # One upstream call. `stream: true` returns a callable body that relays
      # the frames as they arrive; otherwise the reply is buffered. Any
      # transport failure or upstream >=500 -> 503 {"error":"engine unavailable"}
      # (the single shape, never the engine's error body).
      def forward(port, path, method: 'GET', headers: {}, body: nil, stream: false,
                  host: '127.0.0.1')
        if stream
          return [200, streaming_headers, Kernel.proc { |out| relay(out, host, port, path, method, headers, body) }]
        end

        begin
          http = @http_factory.call(host, port, open_timeout: OPEN_TIMEOUT,
                                    read_timeout: BUFFERED_READ_TIMEOUT)
          response = http.request(build_request(path, method, headers, body))
        rescue StandardError => e
          warn("citri-server: engine upstream error: #{e.class}: #{e.message}")
          return buffered_error
        end

        # Never relay an upstream error body: a >=500 becomes the pinned shape.
        return buffered_error if response.code.to_i >= 500

        relayed = relay_headers(response)
        relayed['x-accel-buffering'] = 'no'
        [response.code.to_i, relayed, [response.body.to_s]]
      rescue StandardError => e
        warn("citri-server: engine upstream error: #{e.class}: #{e.message}")
        buffered_error
      end

      private

      def streaming_headers
        { 'content-type' => 'text/event-stream',
          'cache-control' => 'no-cache',
          'x-accel-buffering' => 'no',
          'x-content-type-options' => 'nosniff' }
      end

      def relay_headers(response)
        headers = {}
        response.each_header do |name, value|
          headers[name.downcase] = value unless STRIP_RESPONSE_HEADERS.include?(name.downcase)
        end
        headers['x-content-type-options'] = 'nosniff'
        headers
      end

      def buffered_error
        [503, { 'content-type' => 'application/json; charset=utf-8',
                'cache-control' => 'no-store',
                'x-content-type-options' => 'nosniff' },
         [JSON.generate(error: 'engine unavailable')]]
      end

      def build_request(path, method, headers, body)
        klass = case method.to_s.upcase
                when 'GET' then Net::HTTP::Get
                when 'POST' then Net::HTTP::Post
                when 'PUT' then Net::HTTP::Put
                when 'DELETE' then Net::HTTP::Delete
                else raise ArgumentError, "citri-server: unsupported method #{method.inspect}"
                end
        request = klass.new(path)
        headers.each { |name, value| request[name.to_s] = value }
        request.body = body if body
        request
      end

      # Runs inside the streaming body (the Rack server calls it with its own
      # receiver; Kernel.proc keeps self bound to this instance). Every client
      # write failure — EPIPE included — closes the upstream and returns quietly.
      def relay(out, host, port, path, method, headers, body)
        http = nil
        begin
          http = @http_factory.call(host, port, open_timeout: OPEN_TIMEOUT,
                                    read_timeout: STREAM_READ_TIMEOUT)
          http.request(build_request(path, method, headers, body)) do |response|
            response.read_body do |chunk|
              out.write(chunk)
              out.flush if out.respond_to?(:flush)
            end
          end
        rescue StandardError # connect refused/timeout/reset, EPIPE on client write...
          warn("citri-server: engine stream error: #{$!.class}: #{$!.message}")
          nil # write nothing: the client sees a truncated/closed stream
        ensure
          http&.finish
          out.close rescue nil
        end
      end
    end
  end
end