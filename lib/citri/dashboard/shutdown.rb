# frozen_string_literal: true

module Citri
  module Dashboard
    # Chained INT/TERM traps shared by Middleware (engine side) and Proxy
    # (dashboard side, Wave 2). Moved verbatim from Middleware, but the
    # resource to close is the abstract hook `shutdown_resource!` (Middleware:
    # recorder close; Proxy: tracked upstream sockets).
    module ShutdownTraps
      # First SSE subscription: chain INT/TERM so the SSE bodies wake before
      # WEBrick joins request threads. Trap blocks may not take mutexes
      # (ThreadError), so they only hand off to a thread; the thread closes
      # the resource, then chains the previous handler.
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
        shutdown_resource!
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
    end
  end
end