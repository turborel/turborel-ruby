# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # A connection, against a server of the test's own script.
    class ConnectionTest < Minitest::Test
      include TestSupport

      def connect(server, offer: Offers.default, mechanism: Trust.new, timeouts: DEFAULT_TIMEOUTS)
        Client.connect_to(server.target, user: "ann", mechanism:, offer:, timeouts:)
      end

      # Verifies: [CLIENT What a connection asks for] a connection asks for
      # every capability but compression, in Hello, unless told.
      def test_hello_asks_for_every_capability_but_compression
        server = FakeServer.new do |peer|
          kind, body = peer.frame
          peer.ready
          peer.frame
          [kind, body]
        end
        connect(server).terminate
        kind, body = server.join

        assert_equal Protocol::Requests.hello(user: "ann", mechanism: "trust", initial: "",
                                              capabilities: Protocol::Capabilities::ALL - ["compression"]),
                     Protocol::Frame.encode(kind, body)
      end

      # Verifies: [PROTOCOL Opening a connection] accepted, the server sends a
      # Status for each setting, then Ready, whose capabilities are read in
      # the table's order, those this side does not know left out.
      def test_statuses_then_ready
        server = FakeServer.new do |peer|
          peer.frame
          peer.status("SCHEMA", "S")
          peer.ready(%w[status unknown notices], authorization: "BOB")
          peer.frame
        end
        connection = connect(server)

        assert_equal "BOB", connection.authorization
        assert_equal %w[notices status], connection.granted
        assert_equal({ "SCHEMA" => "S" }, connection.settings)
        assert_equal "S", connection.setting("SCHEMA")
        connection.terminate
      end

      # Verifies: [PROTOCOL Opening a connection] each Challenge answered by
      # an Answer until Ready.
      def test_challenges_are_answered
        echo = Class.new(Mechanism) do
          define_method(:name) { "echo" }
          define_method(:answer) { |challenge| challenge.reverse }
        end
        mechanism = echo.new
        server = FakeServer.new do |peer|
          peer.frame
          peer.write(Protocol::Frame.encode("C".ord, Protocol::Writer.new.bytes("ab").to_s))
          answer = peer.frame
          peer.ready
          peer.frame
          answer
        end
        connect(server, mechanism:).terminate

        assert_equal ["A".ord, Protocol::Writer.new.bytes("ba").to_s], server.join
      end

      # Verifies: [PROTOCOL Opening a connection] refused, the server sends an
      # Error and closes: the refusal is the failure, its credentials refused
      # 28000.
      def test_refusal_is_the_failure
        server = FakeServer.new do |peer|
          peer.frame
          peer.error(-919, "28000", "the user or the password is wrong")
        end
        error = assert_fails([-919, "28000"]) { connect(server) }

        assert_equal "the user or the password is wrong", error.message
      end

      # A stream the server closed after its refusal: a write fails, and a
      # read gives what the server sent first.
      class Refused
        def initialize(sent) = @sent = sent.b
        def write(_bytes) = raise(Errno::EPIPE)
        def flush = nil
        def close = nil

        def readpartial(size)
          raise EOFError if @sent.empty?

          @sent.slice!(0, size)
        end
      end

      # Verifies: [PROTOCOL A refusal before Hello] a server's Error sent
      # before it read Hello, which could not be written, given as the
      # failure, 08004 past its connections; a write that fails with no
      # Error sent, a connection failure.
      # Verifies: [PROTOCOL A refusal not to be retried] 08T01 at login given
      # whole, as the server told it; in reply to a session's next request,
      # the connection lost.
      def test_refusals_before_and_at_hello
        refusal = Protocol::Writer.new.i32(-919).str("08004").str("too many connections").flag(false).flag(false)
        frame = Protocol::Frame.encode("E".ord, refusal.flag(false).to_s)
        refused = assert_fails([-919, "08004"]) do
          Connection.open(Refused.new(frame), user: "ann", mechanism: Trust.new)
        end

        assert_equal "too many connections", refused.message
        assert_fails { Connection.open(Refused.new(""), user: "ann", mechanism: Trust.new) }
        held = FakeServer.new do |peer|
          peer.frame
          peer.error(-919, "08T01", "held by the operator: back at noon")
        end
        error = assert_fails([-919, "08T01"]) { connect(held) }

        assert_equal "held by the operator: back at noon", error.message
        later = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.error(-919, "08T01", "held by the operator")
        end
        connection = connect(later)

        assert_fails([-919, "08T01"]) { connection.query("VALUES 1") }
        assert_predicate connection, :lost?
      end

      # Verifies: [PROTOCOL Opening a connection] a Notice of 01T03 before
      # Ready, the user's default role passed over, kept as any notice is;
      # Hello's tail 21 database and 22 role sent as the offer names them.
      # Verifies: [PROTOCOL Hello 'H'] tags 21 and 22, of the database and
      # the role.
      def test_a_role_passed_over_and_hello_names
        server = FakeServer.new do |peer|
          peer.frame => [_, hello]
          peer.notice("01T03", "the default role AUDITOR was passed over")
          peer.ready([Protocol::Capabilities::NOTICES])
          peer.frame
          hello
        end
        offer = Offers.default.with(capabilities: [], database: "SALES", role: "CLERK")
        connection = connect(server, offer:)

        assert_equal ["01T03"], connection.take_notices.map(&:sqlstate)
        connection.terminate

        assert server.join.end_with?(writer.u8(21).str("SALES").u8(22).str("CLERK").to_s)
      end

      # Verifies: [PROTOCOL ChangeUser 'U'] tag 22 names the new session's
      # role, needing role granted, else refused before anything is sent;
      # a ChangeUser refused fails the connection.
      # Verifies: [PROTOCOL Reset 'W'] a Reset refused with 0P000, a role
      # granted no more, closes the connection.
      def test_roles_at_change_user_and_reset
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready(%w[change-user reset role])
          peer.frame => [_, changed]
          peer.ready(%w[change-user reset role], authorization: "BOB")
          peer.frame
          peer.error(-919, "0P000", "the role CLERK is granted to BOB no more")
          changed
        end
        connection = connect(server)
        connection.change_user("bob", Trust.new, role: "CLERK")

        assert_equal "BOB", connection.authorization
        assert_fails([-919, "0P000"]) { connection.reset }
        assert_predicate connection, :lost?

        assert server.join.end_with?(writer.u8(22).str("CLERK").to_s)
        plain = FakeServer.new do |peer|
          peer.frame
          peer.ready(%w[change-user])
          peer.frame
          peer.error(-919, "28000", "the user or the password is wrong")
        end
        connection = connect(plain)

        assert_fails { connection.change_user("bob", Trust.new, role: "CLERK") }
        assert_fails([-919, "28000"]) { connection.change_user("bob", Trust.new) }
        assert_predicate connection, :lost?
      end

      # Verifies: [PROTOCOL Reset 'W'] a Reset refused otherwise than of
      # its role keeps the connection.
      def test_a_reset_refused_keeps_the_connection
        kept = FakeServer.new do |peer|
          peer.frame
          peer.ready(%w[reset])
          peer.frame
          peer.error(-900, "0A000", "not now")
          peer.frame
        end
        refusing = connect(kept)

        assert_fails([-900, "0A000"]) { refusing.reset }
        refute_predicate refusing, :lost?
        refusing.terminate
      end

      # Verifies: [PROTOCOL Error 'E'] an Error of class 08 but 08003 ends
      # the connection, and of class 28 with SQLCODE -919; a statement's
      # class 28 of another SQLCODE, as 28T02, keeps it.
      def test_errors_that_end_the_connection
        failure = lambda { |code, state|
          Failure.new(sqlcode: code, sqlstate: state, message: "", rule: nil, position: nil, active: false,
                      diagnostics: nil)
        }

        assert Wire.ends_connection?(failure.call(-919, "08006"))
        refute Wire.ends_connection?(failure.call(-919, "08003"))
        assert Wire.ends_connection?(failure.call(-919, "28000"))
        refute Wire.ends_connection?(failure.call(-104, "28T02"))
        refute Wire.ends_connection?(failure.call(-104, "28000"))
        refute Wire.ends_connection?(failure.call(-103, "42000"))
      end

      # Verifies: [PROTOCOL Opening a connection] a server that sends no Ready
      # loses the connection.
      def test_no_ready_loses_the_connection
        server = FakeServer.new do |peer|
          peer.frame
          peer.write(Protocol::Frame.encode("S".ord, ""))
        end

        assert_fails { connect(server) }
      end

      # Verifies: [PROTOCOL Compressed frames] a z frame received where
      # compression was not granted fails the connection.
      def test_z_frame_without_the_grant_fails
        server = FakeServer.new do |peer|
          peer.frame
          ready = Protocol::Writer.new.str("ANN").raw("\x07" * 16).strs([]).str("t").to_s
          peer.write(Protocol::Compression.compress_frames(Protocol::Frame.encode("R".ord, ready + (" " * 2000)), 0))
        end

        assert_fails { connect(server) }
      end

      # Verifies: [PROTOCOL Opening a connection] Ready at login is never
      # compressed; once compression is granted, a compressed reply is
      # inflated, and a request past the threshold is sent compressed.
      def test_compression_begins_after_ready
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready(%w[compression])
          peer.write(Protocol::Compression.compress_frames(
                       Protocol::Frame.encode("T".ord, Protocol::Writer.new.str("A").str("x" * 3000).to_s), 0
                     ))
          long = peer.frame
          peer.complete
          [long, peer.frame]
        end
        connection = connect(server, offer: Offers.compressed(Offers.default))

        assert connection.granted?("compression")
        connection.query("VALUES '#{"y" * 4000}'")

        assert_equal "x" * 3000, connection.setting("A")
        connection.terminate
        (long_kind, long_body), (kind,) = server.join

        assert_equal ["z".ord, "X".ord], [long_kind, kind]
        assert_equal Protocol::Requests.query("VALUES '#{"y" * 4000}'", ends: false),
                     Protocol::Frame.encode(*Protocol::Compression.decompress(long_body))
      end

      # Verifies: [CLIENT Timeouts] each step of the login waits the connect
      # timeout; a wait that runs out loses the connection (08006), saying
      # the server did not answer in time.
      def test_login_waits_the_connect_timeout
        server = FakeServer.new { |peer| peer.frame && peer.rest }
        error = assert_fails { connect(server, timeouts: Timeouts.new(connect: 0.05, read: nil)) }

        assert_match(/did not answer in time/, error.message)
        server.join
      end

      # Verifies: [CLIENT Timeouts] the read timeout, none by default, bounds
      # each read after the login, and the program may change it.
      def test_read_timeout
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.rest
        end
        connection = connect(server)

        assert_nil connection.read_timeout
        connection.read_timeout = 0.05

        assert_in_delta 0.05, connection.read_timeout
        assert_fails { connection.send(:receive) }
        assert_predicate connection, :lost?
        server.join
      end

      # Verifies: [CLIENT Timeouts] replies taken up to 16 MiB, or as many
      # bytes as the program says; a longer one loses the connection.
      def test_longest_reply_taken
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.status("A", "x" * 100)
          peer.rest
        end
        connection = connect(server)

        assert_equal Protocol::Frame::MAX_BODY, connection.max_body
        connection.max_body = 10
        assert_fails { connection.send(:receive) }
        server.join
      end

      # Verifies: [CLIENT Connecting] terminate ends the session, a failing
      # commit's failure given; the connection takes no more after.
      def test_terminate_gives_a_failing_commit
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.error(-913, "40002", "a deferred constraint is not satisfied")
        end
        connection = connect(server)

        assert_fails([-913, "40002"]) { connection.terminate }
        assert_predicate connection, :lost?
        assert_fails { connection.terminate }
      end

      # Verifies: [CLIENT Connecting] disconnect rolls back a transaction open,
      # then sends Terminate; with none open, Terminate alone; a copy under
      # way abandoned first; a rollback that loses the connection passed
      # over, the connection closed; one refused, the connection kept, its
      # failure given; a lost connection left as it is.
      def test_disconnect_rolls_back_first
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready([Protocol::Capabilities::COPY])
          sent = [peer.frame]
          peer.complete(active: true)
          sent << peer.frame << peer.frame
          peer.complete(active: true)
          sent << peer.frame
          peer.complete
          sent << peer.frame
        end
        connection = connect(server)
        connection.query("INSERT INTO T VALUES (1)")
        connection.copy_in("T")

        assert_nil connection.disconnect
        assert_predicate connection, :lost?
        assert_nil connection.disconnect
        sent = server.join

        assert_equal [%w[Q I N Q X], "ROLLBACK"], [sent.map { _1.first.chr }, sent[3].last.byteslice(4, 8)]
      end

      # Verifies: [CLIENT Connecting] disconnect with no transaction open sends
      # Terminate alone; a rollback the server refuses keeps the
      # connection, its failure given; one that loses it passed over.
      def test_disconnect_and_its_rollback_failing
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          sent = []
          2.times do
            sent << peer.frame
            peer.complete(active: true)
          end
          sent << peer.frame
          peer.error(-900, "0A000", "no", active: true)
          sent << peer.frame
          sent
        end
        connection = connect(server)
        connection.query("VALUES 1")
        connection.query("VALUES 2")

        assert_fails([-900, "0A000"]) { connection.disconnect }
        refute_predicate connection, :lost?
        assert_nil connection.disconnect
        assert_predicate connection, :lost?
        assert_equal(%w[Q Q Q Q], server.join.map { _1.first.chr })
        quiet = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
        end
        connection = connect(quiet)

        assert_nil connection.disconnect
        assert_equal "X".ord, quiet.join.first
      end

      # Verifies: [CLIENT Running statements] the canceller sends the key
      # Ready gave on a connection of its own.
      def test_canceller_sends_the_key
        cancel = FakeServer.new(&:frame)
        canceller = Canceller.new(cancel.target, "\x07" * 16)

        assert_nil canceller.cancel(1)
        assert_equal ["Z".ord, "\x07" * 16], cancel.join
        assert_equal "#<Turborel::Client::Canceller>", canceller.inspect
      end

      # Verifies: [CLIENT Connecting] password and SCRAM are refused over
      # plain TCP before anything is sent (28000), unless SCRAM is asked for
      # in the clear.
      def test_secrets_refused_over_plain_tcp
        target = Targets.tcp("127.0.0.1", 1)

        assert_fails([-919, "28000"]) { Client.connect_to(target, user: "a", mechanism: Password.new("p")) }
        assert_fails([-919, "28000"]) { Client.connect_to(target, user: "a", mechanism: Scram.new("p")) }
        assert_fails do
          Client.connect_to(target, user: "a", mechanism: Scram.new("p", clear: true),
                                    timeouts: Timeouts.new(connect: 1, read: nil))
        end
      end

      # Verifies: [PROTOCOL Ready 'R'] the cancel key is the client's secret:
      # never shown.
      def test_cancel_key_is_never_shown
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
        end
        connection = connect(server)

        refute_includes connection.inspect, "\x07"
        refute_includes connection.canceller.inspect, "\x07"
        connection.terminate
      end

      # Verifies: [CLIENT Connecting] a connection over a stream the program
      # opened: bounded by its maker, so its read timeout is not set here,
      # and no canceller, as its server cannot be reached again.
      def test_a_stream_of_the_programs_own
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
        end
        connection = Connection.open(TCPSocket.new("127.0.0.1", server.port), user: "ann", mechanism: Trust.new)

        assert_nil connection.read_timeout
        assert_nil connection.canceller
        assert_nil connection.target
        assert_fails { connection.read_timeout = 1 }
        connection.terminate
        server.join
      end

      # Verifies: [PROTOCOL Compressed frames] once compression is granted, a
      # compressed reply is inflated; a lost connection takes no more.
      def test_compressed_replies_are_inflated
        status = Protocol::Frame.encode("T".ord, Protocol::Writer.new.str("A").str("x" * 3000).to_s)
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready(%w[compression])
          peer.write(Protocol::Compression.compress_frames(status, 0) + Protocol::Frame.encode("G".ord, "") + status)
          peer.rest
        end
        connection = connect(server, offer: Offers.compressed(Offers.default))

        assert_kind_of Protocol::Replies::Pong, connection.send(:receive)
        assert_equal "x" * 3000, connection.setting("A")
        connection.max_body = 1
        assert_fails { connection.send(:receive) }
        assert_fails { connection.send(:receive) }
        server.join
      end

      # Verifies: [CLIENT What the server tells] a session setting as the
      # server last told it, and all of them, with no round trip: a later
      # Status replacing an earlier one.
      def test_settings_as_last_told
        server = FakeServer.new do |peer|
          peer.frame
          peer.status("SCHEMA", "A")
          peer.status("SCHEMA", "B")
          peer.status("READ_ONLY", "NO")
          peer.ready
          peer.frame
        end
        connection = connect(server)

        assert_equal "B", connection.setting("SCHEMA")
        assert_nil connection.setting("NONE")
        assert_equal({ "SCHEMA" => "B", "READ_ONLY" => "NO" }, connection.settings)
        connection.terminate
      end

      # Verifies: [PROTOCOL Terminate 'X'] after Terminate the server sends
      # nothing, a notice, a status or a Pong before it closes, or a failing
      # commit's Error; any other reply a connection failure, as the server
      # answers no Terminate; the connection lost and its stream closed even
      # as the wait for the close runs out.
      def test_terminate_takes_no_answer
        answered = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.complete
        end
        assert_fails { connect(answered).terminate }
        answered.join
        noticed = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.notice("01T01", "rolled back")
        end

        assert_nil connect(noticed).terminate
        noticed.join
      end

      # Verifies: [CLIENT Connecting] terminate waits for the server to
      # close at most the read timeout; past it the connection is lost, its
      # stream closed.
      def test_terminate_that_runs_out
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          sleep 0.3
        end
        connection = connect(server)
        connection.read_timeout = 0.05

        assert_fails { connection.terminate }
        assert_predicate connection, :lost?
        assert_predicate connection.instance_variable_get(:@stream).instance_variable_get(:@io), :closed?
        server.join
      end

      # Verifies: [PROTOCOL Query 'Q'] a query's rows broken off by Suspended
      # lose the connection, as a direct query has no cursor to suspend.
      def test_a_query_suspended_is_broken_off
        server = FakeServer.new do |peer|
          peer.frame
          peer.ready
          peer.frame
          peer.description("N")
          peer.rows([1])
          peer.reply("S")
          peer.rest
        end
        connection = connect(server)

        assert_fails { connection.query("SELECT N FROM T") }
        assert_predicate connection, :lost?
        server.join
      end

      # Verifies: [CLIENT Running statements] a cancel gives up after its
      # limit, the program's here, as after 10 seconds by default, its
      # connection closed (08006).
      def test_a_cancel_gives_up
        silent = FakeServer.new do |peer|
          peer.frame
          peer.rest
        end
        refused = assert_fails { Canceller.new(silent.target, "\x07" * 16).cancel(0.05) }

        assert_match(/did not answer in time/, refused.message)
        assert_equal 10, CANCEL_WITHIN
        silent.join
      end
    end
  end
end
