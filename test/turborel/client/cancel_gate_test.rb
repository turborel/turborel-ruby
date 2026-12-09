# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # A cancel kept to its own statement (RULES.md D18), by the gate alone
    # and over a connection of the test's own script.
    class CancelGateTest < Minitest::Test
      include TestSupport

      # Verifies: [CLIENT Running statements] a cancel bound, as it is made,
      # to the request running then or else the next sent, sent only while
      # that request runs and is the last sent: none of a request that has
      # ended, nor once another is sent, nor twice at once; a copy's frames
      # no request of their own.
      def test_a_cancel_bound_to_its_request
        gate = CancelGate.new
        before = gate.bound
        gate.sending(true)
        during = gate.bound

        assert_equal [1, 1], [before, during]
        assert(gate.cancels?(before) { nil })
        gate.sending(false)

        assert(gate.cancels?(during) { refute gate.cancels?(during) { flunk } })
      end

      # Verifies: [CLIENT Running statements] a late cancel sends nothing:
      # of a request that has ended, or once another is sent.
      def test_a_late_cancel
        gate = CancelGate.new
        gate.sending(true)
        gate.ended

        refute gate.cancels?(1) { flunk }, "late: the request ended"
        assert_equal 2, gate.bound
        gate.sending(true)
        gate.ended
        gate.sending(true)

        refute gate.cancels?(2) { flunk }, "late: another request sent"
      end

      # Verifies: [CLIENT Running statements] while a Cancel is on its way,
      # until the server has closed its connection, the connection sends no
      # request, so the Cancel can reach no statement after its own.
      def test_no_request_while_a_cancel_is_on_its_way
        gate = CancelGate.new
        gate.sending(true)
        order = Thread::Queue.new
        on_its_way = Thread::Queue.new
        cancel = Thread.new { gate.cancels?(1) { on_its_way << true and sleep(0.05) and order << :cancelled } }
        on_its_way.pop
        gate.ended
        gate.sending(true)
        order << :sent
        cancel.join

        assert_equal %i[cancelled sent], [order.pop, order.pop]
      end

      # Verifies: [CLIENT Running statements] a canceller of a connection
      # whose statement has ended sends nothing, and opens no connection.
      def test_a_late_cancel_sends_nothing
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.complete
          peer.frame
        end
        connection = Client.connect_to(server.target, user: "ann", mechanism: Trust.new)
        canceller = connection.canceller
        connection.query("COMMIT")

        refute canceller.cancel(1)
        connection.terminate
        server.join
      end
    end
  end
end
