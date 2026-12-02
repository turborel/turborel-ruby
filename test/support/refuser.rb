# frozen_string_literal: true

require "socket"
require_relative "fake_server"

module Turborel
  # A server of a test's own script on loopback (RULES.md R-TEST-5) that
  # refuses the first connection it takes as not to be tried again,
  # SQLSTATE 08T01, before reading Hello or, if asked, after it, then
  # waits for the client to close. It takes no other connection, so a test
  # sees whether the client came again.
  class Refuser
    # The refusal's message, as the server sends it.
    MESSAGE = "the database is held: the account is suspended, call support"
    # The longest it waits for the client to close, in seconds.
    PATIENCE = 10

    # A refuser that reads Hello first if +read_hello+.
    def initialize(read_hello: false)
      @listener = TCPServer.new("127.0.0.1", 0)
      @thread = Thread.new do
        Thread.current.report_on_exception = false
        socket = @listener.accept
        socket.timeout = PATIENCE
        Refuser.refuse(FakeServer::Peer.new(socket), read_hello)
      ensure
        socket&.close
      end
    end

    # @return [Integer] the port it listens on
    def port = @listener.addr[1]

    # Waits for the refusal to end, then tells whether another connection
    # was made to it, which none took.
    def another?
      @thread.join
      Refuser.waiting?(@listener)
    ensure
      @listener.close
    end

    # Refuses +peer+'s connection, its Hello read first if +read_hello+.
    def self.refuse(peer, read_hello)
      peer.frame if read_hello
      peer.error(Error::CONNECTION_FAILURE_SQLCODE, Error::REFUSED_NO_RETRY_SQLSTATE, MESSAGE)
      peer.rest
    rescue IO::TimeoutError
      nil
    end

    # Whether a connection to +listener+ waits to be taken.
    def self.waiting?(listener) = !listener.accept_nonblock(exception: false).is_a?(Symbol)
  end
end
