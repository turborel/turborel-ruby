# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # The SQL-agent's connection statements, against a server of the test's
    # own script.
    class AgentTest < Minitest::Test
      include TestSupport

      # Verifies: [CLIENT The SQL-agent] CONNECT of a name in use refused
      # with 08002, nothing connected again; SET CONNECTION and DISCONNECT
      # of a name not open refused with 08003; the program's connection kept
      # and current, its statements sent to it.
      def test_names_in_use_and_not_open
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.complete(0, "00000")
          peer.frame.first
        end
        made = 0
        agent = Agent.new(lambda { |_server, _user|
          made += 1
          Client.connect_to(server.target, user: "ann", mechanism: Trust.new)
        })
        agent.query("CONNECT TO 'here' AS 'one'")
        assert_fails([-919, "08002"]) { agent.query("CONNECT TO 'here' AS 'one'") }

        assert_fails([-919, "08003"]) { agent.query("SET CONNECTION 'two'") }
        assert_fails([-919, "08003"]) { agent.query("DISCONNECT 'two'") }
        assert_equal [1, "ONE", "00000"], [made, agent.current_name, agent.query("VALUES 1").sqlstate]
        agent.terminate

        assert_equal "X".ord, server.join
      end
    end
  end
end
