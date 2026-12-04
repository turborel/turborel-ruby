# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # The end of a connection, against a server of the test's own script
    # that closes as turboreld does [PROTOCOL The end of a connection].
    class EndTest < Minitest::Test
      include TestSupport

      # SQLCODE and SQLSTATE of the server's Error that fails a connection.
      FATAL = [-919, "08006"].freeze

      def connect(server, offer: Offers.default)
        Client.connect_to(server.target, user: "ann", mechanism: Trust.new, offer:)
      end

      # The seconds the block takes.
      def timed
        began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        yield
        Process.clock_gettime(Process::CLOCK_MONOTONIC) - began
      end

      # Verifies: [PROTOCOL The end of a connection] the server's last
      # reply, an Error that fails the connection, read, then the end of
      # the stream, before the client takes the connection as gone and
      # closes, so the server's read of what the client sends ends at once.
      def test_the_last_reply_then_the_end
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.error(*FATAL, "the server's own words")
        end
        connection = connect(server)
        error = assert_fails(FATAL) { connection.query("VALUES 1") }

        assert_equal ["the server's own words", true], [error.message, connection.lost?]
        assert_operator timed { server.join }, :<, 0.9
      end

      # Verifies: [PROTOCOL The end of a connection] Terminate with requests
      # pipelined behind it: the session's end read as the stream ends, no
      # request after it answered, the Terminate not failing.
      def test_terminate_with_requests_behind_it
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
        end
        connection = connect(server)
        behind = Protocol::Requests.query("VALUES 1", ends: true) * 3
        connection.send(:send_frame, Protocol::Requests.terminate + behind)

        assert_nil connection.send(:terminated)
        server.join
      end

      # Verifies: [PROTOCOL The end of a connection] an Error that fails the
      # connection with requests pipelined behind it reported as the server
      # sent it, not as 08006 of the driver's own: the pipeline's run gives
      # it, and each request after it fails as lost by that Error.
      def test_a_fatal_error_with_requests_behind_it
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          3.times { peer.frame }
          peer.error(-919, "08T01", "the database is held")
        end
        connection = connect(server)
        piped = connection.pipeline.query("VALUES 1").query("VALUES 2").query("VALUES 3")
        error = assert_fails([-919, "08T01"]) { piped.run }

        assert_equal ["the database is held", true], [error.message, connection.lost?]
        assert_same error, assert_raises(Error) { connection.query("VALUES 4") }
        server.join
      end

      # Verifies: [PROTOCOL The end of a connection] a server that takes TCP
      # over TLS alone refuses a client in the clear before Hello with one
      # Error, read before the end of the stream and reported.
      def test_a_server_of_tls_alone_refuses_the_clear
        server = FakeServer.new do |peer|
          peer.error(-919, "08004", "this server takes TCP connections over TLS only")
        end
        refused = assert_fails([-919, "08004"]) { connect(server) }

        assert_equal "this server takes TCP connections over TLS only", refused.message
        server.join
      end
    end
  end
end
