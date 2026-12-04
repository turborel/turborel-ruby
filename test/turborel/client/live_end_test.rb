# frozen_string_literal: true

require "test_helper"
require_relative "../../server/live_server"

module Turborel
  module Client
    # How a live server ends a connection, and how the driver reads it
    # [PROTOCOL The end of a connection] (RULES.md R-TEST-8), skipped
    # without one.
    class LiveEndTest < Minitest::Test
      include TestSupport
      include LiveServer::Case

      # A connection as ANN, over TCP on loopback.
      def opened = Client.connect_to(tcp, user: "ann", mechanism: Trust.new)

      # Three queries, pipelined.
      def behind = Protocol::Requests.query("VALUES 1", ends: true) * 3

      # Verifies: [PROTOCOL The end of a connection] Terminate with requests
      # pipelined behind it ends as the stream ends, none of them answered,
      # the Terminate not failing; an Error that fails the connection, of
      # a request malformed, with requests behind it, given as the server
      # sent it, not as 08006 of the driver's own, the request after it
      # lost by it.
      def test_terminate_and_a_fatal_error_with_requests_behind
        ended = opened
        ended.send(:send_frame, Protocol::Requests.terminate + behind)

        assert_nil ended.send(:terminated)
        failing = opened
        failing.send(:send_frame, Protocol::Frame.encode(Protocol::Requests::QUERY, "\x01".b) + behind)
        error = assert_fails { failing.query("VALUES 2") }

        assert_match(/\Aa request received is malformed/, error.message)
        assert_same error, assert_raises(Error) { failing.query("VALUES 3") }
      end

      # Verifies: [PROTOCOL The end of a connection] a server that takes TCP
      # over TLS alone, SERVER.TLS REQUIRED, refuses a client in the clear
      # before Hello with one Error, 08004, read before the end of the
      # stream and reported.
      def test_a_server_of_tls_alone
        LiveServer.another("TLS" => "REQUIRED", "TRUST_LOCAL" => "ON") do |port|
          refused = assert_fails([-919, "08004"]) do
            Client.connect("127.0.0.1", port, user: "ann", mechanism: Trust.new)
          end

          assert_match(/over TLS only/, refused.message)
        end
      end
    end
  end
end
