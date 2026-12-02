# frozen_string_literal: true

require "socket"
require "test_helper"
require_relative "../../support/refuser"

module Turborel
  module Client
    # A connection refused not to be tried again, SQLSTATE 08T01, against
    # servers of the test's own script on loopback: given as the server
    # gave it, never retried, never failed over to the next host.
    class RefusedTest < Minitest::Test
      include TestSupport

      # SQLCODE and SQLSTATE of a refusal not to retry.
      REFUSED = [Error::CONNECTION_FAILURE_SQLCODE, Error::REFUSED_NO_RETRY_SQLSTATE].freeze
      # The refusal's message, as the server sends it.
      MESSAGE = Refuser::MESSAGE

      def settings(*ports)
        hosts = ports.map { "127.0.0.1:#{_1}" }.join(",")
        Settings.from_uri("turborel://ann@#{hosts}/?tls_mode=disable&connect_timeout=5") { nil }
      end

      # Verifies: [CLIENT Several servers] a refusal not to retry, sent
      # before Hello is read, ends the connect with the server's own
      # SQLSTATE 08T01 and message: the first server reached once, the
      # next host never tried.
      def test_refused_before_hello_not_failed_over
        refuser = Refuser.new
        second = TCPServer.new("127.0.0.1", 0)
        error = assert_fails(REFUSED) { settings(refuser.port, second.addr[1]).connect }

        assert_equal MESSAGE, error.message
        refute_predicate refuser, :another?
        refute Refuser.waiting?(second)
      ensure
        second&.close
      end

      # Verifies: [PROTOCOL Opening a connection] a refusal not to retry
      # in reply to Hello, before any Challenge, given as the server gave
      # it, the server reached once.
      def test_refused_in_reply_to_hello
        refuser = Refuser.new(read_hello: true)
        error = assert_fails(REFUSED) { settings(refuser.port).connect }

        assert_equal MESSAGE, error.message
        refute_predicate refuser, :another?
      end

      # Verifies: [PROTOCOL Opening a connection] a Hello that cannot be
      # written, the server having sent its refusal and closed, gives the
      # server's Error, not the write's failure.
      def test_refused_when_hello_cannot_be_written
        listener = TCPServer.new("127.0.0.1", 0)
        client = TCPSocket.new("127.0.0.1", listener.addr[1])
        server = listener.accept
        FakeServer::Peer.new(server).error(Error::CONNECTION_FAILURE_SQLCODE, Error::REFUSED_NO_RETRY_SQLSTATE, MESSAGE)
        client.close_write
        error = assert_fails(REFUSED) { Connection.open(client, user: "ann", mechanism: Trust.new) }

        assert_equal MESSAGE, error.message
      ensure
        [client, server, listener].each { _1&.close }
      end

      # Verifies: [PROTOCOL Opening a connection] a Hello that cannot be
      # written, the server having sent no Error, gives the write's own
      # failure, whether the server sent another frame or nothing at all.
      def test_hello_unwritten_without_a_refusal
        [->(peer) { peer.ready }, ->(_peer) {}].each do |sent|
          listener = TCPServer.new("127.0.0.1", 0)
          client = TCPSocket.new("127.0.0.1", listener.addr[1])
          server = listener.accept
          sent.call(FakeServer::Peer.new(server))
          server.close
          client.close_write
          error = assert_fails { Connection.open(client, user: "ann", mechanism: Trust.new) }

          assert_match(/\Acannot send/, error.message)
        ensure
          [client, server, listener].each { _1&.close }
        end
      end

      # Verifies: [CLIENT Pools] a pool's get, its connection refused not
      # to be tried again, fails with the server's 08T01 after one attempt,
      # no connection kept made.
      def test_pool_get_refused_once
        refuser = Refuser.new
        pool = Pool.new(settings(refuser.port))
        error = assert_fails(REFUSED) { pool.get { flunk "no connection is made" } }

        assert_equal MESSAGE, error.message
        refute_predicate refuser, :another?
        assert_equal [0, 0], pool.counts
      end
    end
  end
end
