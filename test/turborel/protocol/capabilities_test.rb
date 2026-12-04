# frozen_string_literal: true

require "test_helper"

module Turborel
  module Protocol
    # The capabilities of version 1.
    class CapabilitiesTest < Minitest::Test
      # Verifies: [PROTOCOL Capabilities] the twenty-four capabilities, in
      # the table's order, database and role last; names this side does
      # not know left out.
      def test_capabilities_in_order
        assert_equal 24, Capabilities::ALL.size
        assert_equal %w[notices columns database role], [Capabilities::ALL.first] + Capabilities::ALL.last(3)
        assert_equal %w[notices compression], Capabilities.known(%w[compression nope notices])
      end
    end
  end
end
