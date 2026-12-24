# frozen_string_literal: true

require 'socket'

module Citri
  module Router
    # Ephemeral port reservation (P5-D4): bind :0, read the port, close.
    # The TOCTOU window between close and the child's own bind is covered by
    # the supervisor's 3-attempt retry (Wave 2), not here.
    module Ports
      def self.reserve
        server = TCPServer.new('127.0.0.1', 0)
        server.addr[1]
      ensure
        server&.close
      end

      def self.free?(port)
        TCPServer.new('127.0.0.1', port).close
        true
      rescue Errno::EADDRINUSE
        false
      end
    end
  end
end