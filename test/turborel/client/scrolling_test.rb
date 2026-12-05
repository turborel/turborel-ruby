# frozen_string_literal: true

require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # Scrollable cursors, against a server of the test's own script.
    class ScrollingTest < Minitest::Test
      include TestSupport

      GRANTED = Protocol::Capabilities::ALL - [Protocol::Capabilities::COMPRESSION]

      def connect(server) = Client.connect_to(server.target, user: "ann", mechanism: Trust.new)

      # A server that prepares statement 0 of one INTEGER column N, then
      # answers each request after with +replies+' next, the requests kept.
      def scripted(granted, replies)
        FakeServer.new do |peer|
          peer.frame
          peer.ready(granted)
          sent = [peer.frame]
          peer.prepared(0, 0, "N")
          replies.each do |reply|
            sent << peer.frame
            reply.call(peer)
          end
          sent << peer.frame
          sent.map { |kind, body| [kind.chr, body.unpack1("H*")] }
        end
      end

      # A batch of the rows +values+, Suspended after, a row found.
      def found(*values) = ->(peer) { peer.rows(*values.zip) and peer.reply("S") }

      # No row found: Complete of no data.
      def none = ->(peer) { peer.complete(100, "02000", active: true) }

      # Verifies: [PROTOCOL Execute 'E'] granted scroll, Execute's tag 23
      # opens the cursor scrollable, its first rows sent as any cursor's.
      # Verifies: [PROTOCOL Fetch 'F'] tag 24 moves it by each orientation,
      # PRIOR, FIRST, LAST, ABSOLUTE j and RELATIVE j, the row moved to the
      # first sent; a Fetch without it moves NEXT; a move off either end
      # finds none, Complete of 02000; tag 24 of a cursor not scrollable
      # refused (42000), the cursor left as it was.
      def test_open_scrollable_and_fetch_scrolled
        refused = lambda { |peer|
          peer.reply("E", Protocol::Writer.new.i32(-102).str("42000").str("not scrollable").flag(false).flag(false)
                                             .flag(true))
        }
        server = scripted(GRANTED, [found(1), found(3), found(2), found(1), none, found(2), found(3), refused])
        connection = connect(server)
        statement = connection.prepare("SELECT N FROM T ORDER BY N")

        assert_equal [[[1]], true], connection.open_scrollable(statement, [], 1).to_h.values
        moves = [:last, :prior, :first, [:relative, -1], [:absolute, 2], :next]

        assert_equal([[[3]], [[2]], [[1]], [], [[2]], [[3]]],
                     moves.map { connection.fetch_scrolled(statement, _1).rows })
        assert_fails([-102, "42000"]) { connection.fetch_scrolled(statement, :first) }
        refute_predicate connection, :lost?
        connection.terminate
        sent = server.join

        assert_equal "0000000000000000010000000017", sent[1].last
        assert_equal(["1803", "1801", "1802", "1805ffffffffffffffff", "18040200000000000000", ""],
                     sent[2..7].map { _1.last.delete_prefix("0000000001000000") })
      end

      # Verifies: [PROTOCOL Capabilities] scroll needed, else a scrollable
      # cursor refused before anything is sent; an orientation none of
      # those the program's misuse.
      # Verifies: [CLIENT Prepared statements] a scrollable cursor where
      # scroll is not granted, read whole and moved over in memory: before
      # the first row, each move giving the row moved to, none off either
      # end.
      def test_without_scroll
        values = Protocol::Writer.new.u32(3)
        [1, 2, 3].each { |n| Protocol::ValueWriter.row_values(values, [n]) }
        whole = lambda { |peer|
          peer.reply("B", values)
          peer.complete
        }
        done = lambda(&:complete)
        server = scripted(GRANTED - [Protocol::Capabilities::SCROLL], [lambda { |peer|
          peer.prepared(1, 0, "N")
        }, whole, done])
        plain = Turborel::Connection.new(connect(server))
        statement = plain.client.prepare("SELECT N FROM T")

        assert_fails { plain.client.open_scrollable(statement) }
        assert_fails(MISUSED) { plain.client.fetch_scrolled(statement, :sideways) }
        assert_fails(MISUSED) { plain.client.fetch_scrolled(statement, [:absolute, "2"]) }
        moved = plain.scroll("SELECT N FROM T") do |c|
          [c.prior, c.next, c.last, c.next, c.prior, c.first, c.absolute(-2), c.relative(5), c.relative(-1), c.fields]
        end

        assert_equal [nil, [1], [3], nil, [3], [1], [2], nil, [3], ["N"]], moved
        plain.close
      end

      # Verifies: [CLIENT Prepared statements] the plain API's scrollable
      # cursor, granted scroll, the server's: it begins before the first
      # row, a move from before it taken as from row 0, each move a Fetch of
      # one row; closed, its cursor closed and its statement destroyed.
      def test_the_plain_api_on_the_server
        done = lambda(&:complete)
        server = scripted(GRANTED, [found(1), found(2), found(3), found(2), found(3), done, done])
        plain = Turborel::Connection.new(connect(server))
        cursor = plain.scroll("SELECT N FROM T")
        moved = [cursor.relative(2), cursor.next, cursor.prior, cursor.last]
        cursor.close
        cursor.close

        assert_equal [[2], [3], [2], [3]], moved
        assert_fails(MISUSED) { cursor.next }
        plain.close
        sent = server.join

        assert_equal(%w[E F F F F C D], sent[1..7].map(&:first))
        assert_equal(["18040200000000000000", "", "1801", "1803"],
                     sent[2..5].map { _1.last.delete_prefix("0000000001000000") })
      end

      # Verifies: [CLIENT Prepared statements] a cursor left open across its
      # transaction's end closed before its statement runs again
      # (turborel#119), a 24000 of that Close, a cursor the server did
      # close, taken as closed; none closed of a cursor read to its end, or
      # within the transaction.
      def test_a_cursor_kept_open_closed_before_it_runs_again
        cursor_state = lambda { |peer|
          peer.reply("E", Protocol::Writer.new.i32(-510).str("24000").str("not open").flag(false).flag(false)
                                             .flag(false))
        }
        done = lambda(&:complete)
        server = scripted(GRANTED, [found(1), done, done, found(1), done, cursor_state, found(1)])
        connection = connect(server)
        statement = connection.prepare("SELECT N FROM T")
        connection.open_cursor(statement, [], 1)
        connection.query("COMMIT")
        connection.open_cursor(statement, [], 1)
        connection.query("ROLLBACK")
        connection.open_cursor(statement, [], 1)
        connection.terminate

        assert_equal %w[P E Q C E Q C E X], server.join.map(&:first)
      end
    end
  end
end
