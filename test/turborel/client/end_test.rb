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

      # Verifies: [PROTOCOL Errors and notices] 08007, SQLCODE -922, a
      # commit in doubt, given whole as the server sent it; the COMMIT never
      # sent again, nor the transaction replayed, by the low-level client
      # or the plain API's transaction, which sends no ROLLBACK after it.
      def test_a_commit_in_doubt_is_never_sent_again
        doubt = -> { writer.i32(-922).str("08007").str("the commit's outcome is not known") }
        [->(c) { c.query("COMMIT") }, ->(c) { Turborel::Connection.new(c).transaction { |t| t.exec("VALUES 1") } }]
          .each do |commit|
            server = FakeServer.new do |peer|
              peer.frame
              peer.ready
              frames = [peer.frame]
              if frames.last.last.include?("VALUES")
                peer.complete(0, "00000", active: true)
                frames << peer.frame
              end
              peer.reply("E", doubt.call.flag(false).flag(false).flag(false))
              [frames.map(&:last), peer.rest]
            end
            connection = connect(server)
            error = assert_fails([-922, "08007"]) { commit.call(connection) }
            sent, rest = server.join

            assert_equal ["the commit's outcome is not known", true], [error.message, connection.lost?]
            assert_equal [1, ""], [sent.count { _1.include?("COMMIT") }, rest]
          end
      end

      # The Error +state+ of +code+, as the server writes it, of a
      # transaction +active+ or not after it.
      def failure(code, state, active)
        writer.i32(code).str(state).str("#{state} told").flag(false).flag(false).flag(active)
      end

      # Verifies: [PROTOCOL Errors and notices] TBS01 and TBR04, a server
      # serving nothing more: the connection lost, the statement and every
      # one after never sent again on it.
      def test_a_server_gone
        [["TBS01", -917], ["TBR04", -917]].each do |state, code|
          server = FakeServer.new do |peer|
            peer.frame
            peer.ready
            peer.frame
            peer.reply("E", failure(code, state, true))
            peer.rest
          end
          connection = connect(server)
          error = assert_fails([code, state]) { connection.query("UPDATE T SET N = 1") }

          assert_equal ["#{state} told", true], [error.message, connection.lost?], state
          assert_same error, assert_raises(Error) { connection.query("VALUES 1") }
          assert_equal "", server.join, state
        end
      end

      # Verifies: [PROTOCOL Errors and notices] class 40, the transaction
      # ended, the connection kept; TB911, the transaction going on; TB918,
      # TB910, TB912, TB914, TB915, TB916, class 25 and 53100 of a
      # statement, given whole, never of class 08, the connection kept and
      # the transaction as the Error's active flag says; none run again on
      # the driver's own, the next request the program's.
      def test_errors_that_keep_the_connection
        cases = [["40000", -913, false], ["40001", -913, false], ["40002", -913, false], ["TB911", -911, true],
                 ["TB918", -918, true], ["TB910", -910, true], ["TB912", -912, false], ["TB914", -914, false],
                 ["TB915", -915, true], ["TB916", -916, true], ["25000", -917, true], ["25001", -917, true],
                 ["25006", -917, true], ["53100", -917, true]]
        cases.each do |state, code, active|
          server = FakeServer.new do |peer|
            peer.frame
            peer.ready
            peer.frame
            peer.reply("E", failure(code, state, active))
            peer.frame.first
          end
          connection = connect(server)
          error = assert_fails([code, state]) { connection.query("UPDATE T SET N = 1") }

          assert_equal ["#{state} told", false, active], [error.message, connection.lost?, connection.in_transaction?]
          connection.terminate

          assert_equal "X".ord, server.join, state
        end
      end

      # Verifies: [PROTOCOL Errors and notices] 28T02, SQLCODE -104, of a
      # statement on a compute node, and SET SESSION AUTHORIZATION's 28000,
      # of another SQLCODE than -919: given whole, the connection kept and
      # nothing sent again; 28000 of SQLCODE -919, a user dropped while
      # signed in, loses the connection, as the server ends it (Turborel's
      # RULES.md D3720).
      def test_a_certificate_bound_to_other_ranges
        [[-104, "28T02"], [-104, "28000"]].each do |code, state|
          server = FakeServer.new do |peer|
            peer.frame
            peer.ready
            peer.frame
            peer.reply("E", failure(code, state, false))
            peer.frame.first
          end
          connection = connect(server)
          error = assert_fails([code, state]) { connection.query("SET SESSION AUTHORIZATION 'BOB'") }

          assert_equal ["#{state} told", false], [error.message, connection.lost?]
          connection.terminate

          assert_equal "X".ord, server.join
        end
        dropped = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.reply("E", failure(-919, "28000", false))
          peer.rest
        end
        connection = connect(dropped)
        gone = assert_fails([-919, "28000"]) { connection.query("VALUES 1") }

        assert_predicate connection, :lost?
        assert_same gone, assert_raises(Error) { connection.query("VALUES 2") }
        dropped.join
      end

      # Verifies: [PROTOCOL ChangeUser 'U'] a ChangeUser refused fails the
      # connection whatever its SQLSTATE: 0P000 of a role, of SQLCODE -104,
      # and a refusal of another class, as 42000, each loses it.
      def test_a_change_of_user_refused_loses_the_connection
        [[-104, "0P000"], [-102, "42000"]].each do |code, state|
          server = FakeServer.new do |peer|
            peer.frame
            peer.ready(%w[change-user role])
            peer.frame
            peer.error(code, state, "refused")
          end
          connection = connect(server)

          assert_fails([code, state]) { connection.change_user("bob", Trust.new, role: "CLERK") }
          assert_predicate connection, :lost?, state
          server.join
        end
      end
    end
  end
end
