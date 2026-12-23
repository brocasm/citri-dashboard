# frozen_string_literal: true

require 'ipaddr'
require_relative 'middleware'

module Citri
  module Dashboard
    # Engine-side publisher (Phase 2, 02-PLAN §3.2): the metrics surface of
    # Middleware restricted to loopback peers. /monitor is never served here
    # (it moves to the dashboard proxy, Wave 2); any other path passes through
    # to the inner app unchanged.
    class Publisher < Middleware
      def call(env)
        if route_for(env['PATH_INFO'].to_s) && !loopback_peer?(env['REMOTE_ADDR'])
          return json_response(403, { error: 'loopback access only' }, 'no-store')
        end
        super
      end

      private

      def route_for(path)
        path == '/metrics' || path == '/metrics/stream'
      end

      # Fail closed: a nil or malformed REMOTE_ADDR is not a loopback peer.
      def loopback_peer?(addr)
        IPAddr.new(addr.to_s).native.loopback?
      rescue IPAddr::InvalidAddressError, ArgumentError
        false
      end
    end
  end
end