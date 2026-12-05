# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # How long a connection waits, against a server of the test's own
    # script.
    class TimeoutsTest < Minitest::Test
      include TestSupport

      def connect(server) = Client.connect_to(server.target, user: "ann", mechanism: Trust.new)

      # Verifies: [CLIENT Timeouts] a wait a signal interrupts (EINTR) made
      # again with the time left of its limit, never the whole timeout
      # again, and no failure of the connection by itself: a read of 0.6
      # seconds, signalled twice while it waits, ends as its limit does.
      def test_a_wait_a_signal_interrupts_goes_on_with_the_time_left
        skip unless Signal.list.key?("USR2")

        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.rest
        end
        connection = connect(server)
        connection.read_timeout = 0.6
        signals = 0
        previous = Signal.trap("USR2") { signals += 1 }
        begin
          signaller = Thread.new { [0.2, 0.2].each { sleep(_1) and Process.kill("USR2", Process.pid) } }
          began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          failed = assert_fails { connection.send(:receive) }
          waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - began
          signaller.join
        ensure
          Signal.trap("USR2", previous || "DEFAULT")
        end

        assert_equal [2, true], [signals, waited.between?(0.55, 0.95)], waited
        assert_match(/in time/, failed.message)
        server.join
      end
    end
  end
end
