# frozen_string_literal: true

require 'test_helper'
require 'citri/router/ports'

# W1-T2: ephemeral port reservation (P5-D4). The binding contract, not the
# numeric range: reserve returns a port that can be rebound after close.
class RouterPortsTest < Minitest::Test
  def test_reserve_returns_an_integer_port_that_binds
    port = Citri::Router::Ports.reserve
    assert_kind_of Integer, port
    server = TCPServer.new('127.0.0.1', port) # contract: rebind succeeds
    assert_operator port, :>, 0
  ensure
    server&.close
  end

  def test_free_is_true_after_close
    port = Citri::Router::Ports.reserve
    assert Citri::Router::Ports.free?(port)
  end

  def test_free_is_false_while_a_listener_is_open
    port = Citri::Router::Ports.reserve
    server = TCPServer.new('127.0.0.1', port)
    refute Citri::Router::Ports.free?(port)
  ensure
    server&.close
  end
end