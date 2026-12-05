# frozen_string_literal: true

require "test_helper"
require_relative "../../server/live_server"

module Turborel
  module Client
    # Scrollable cursors on a live server (RULES.md R-TEST-8), skipped
    # without one.
    class LiveScrollTest < Minitest::Test
      include TestSupport
      include LiveServer::Case

      # Verifies: [PROTOCOL Execute 'E'] granted scroll, a query's cursor
      # opened scrollable, its first rows sent, open past its last row.
      # Verifies: [PROTOCOL Fetch 'F'] each orientation moves it and the
      # first row sent is the one moved to; a move off either end finds
      # none, 02000, the cursor left open; tag 24 of a cursor not scrollable
      # refused, 42000, the cursor open as it was.
      # Verifies: [PROTOCOL Capabilities] scroll granted, as every
      # connection asks it by default.
      def test_a_scrollable_cursor
        connect do |c|
          c.query("CREATE TABLE SCROLLED (N INTEGER)")
          c.query("INSERT INTO SCROLLED VALUES (1), (2), (3), (4)")
          all = c.prepare("SELECT N FROM SCROLLED ORDER BY N")
          first = c.open_scrollable(all, [], 2)

          assert_equal [true, [[1], [2]], true], [c.granted?(Protocol::Capabilities::SCROLL), first.rows, first.more]
          moves = [:last, :prior, :first, [:absolute, -2], [:relative, -1], :next, [:relative, 9], :prior,
                   [:absolute, 0]]

          assert_equal([[[4]], [[3]], [[1]], [[3]], [[2]], [[3]], [], [[4]], []],
                       moves.map { c.fetch_scrolled(all, _1).rows })
          assert_equal [[[2], [3]], true], c.fetch_scrolled(all, [:absolute, 2], 2).to_h.values
          c.close(all)
          forward = c.prepare("SELECT N FROM SCROLLED ORDER BY N")
          c.open_cursor(forward, [], 1)

          assert_equal "42000", assert_raises(Error) { c.fetch_scrolled(forward, :first) }.sqlstate
          assert_equal [[2]], c.fetch(forward, 1).rows
          c.query("ROLLBACK")
        end
      end

      # Verifies: [CLIENT Prepared statements] the plain API's scrollable
      # cursor, the server's, moved Next, Prior, First, Last, Absolute(j)
      # and Relative(j), the row moved to given; off either end none, the
      # cursor open until closed.
      def test_the_plain_api
        plain = Turborel.connect("turborel://ann@127.0.0.1:#{server.port}/?tls_mode=disable") { nil }
        plain.exec("CREATE TABLE PLAIN_SCROLL (N INTEGER)")
        plain.exec("INSERT INTO PLAIN_SCROLL VALUES (1), (2), (3)")
        moved = plain.scroll("SELECT N FROM PLAIN_SCROLL ORDER BY N") do |c|
          [c.prior, c.next, c.last, c.next, c.prior, c.first, c.absolute(-2), c.relative(1), c.relative(-5)]
        end

        assert_equal [nil, [1], [3], nil, [3], [1], [2], [3], nil], moved
        plain.exec("ROLLBACK")
        plain.close
      end

      # Verifies: [PROTOCOL Execute 'E'] a transaction's end, by COMMIT or
      # ROLLBACK, closes every cursor opened in it, forward or scrollable: a
      # Fetch of one after fails with 24000, and an Execute of its statement
      # opens it anew, with no Close before it.
      def test_a_cursor_closed_by_its_transaction_s_end
        connect do |c|
          c.query("CREATE TABLE ENDED_CURSOR (N INTEGER)")
          c.query("INSERT INTO ENDED_CURSOR VALUES (1), (2), (3)")
          c.query("COMMIT")
          forward = c.prepare("SELECT N FROM ENDED_CURSOR ORDER BY N")
          scrolled = c.prepare("SELECT N FROM ENDED_CURSOR ORDER BY N DESC")
          c.open_cursor(forward, [], 1)
          c.open_scrollable(scrolled, [], 1)
          c.query("COMMIT")

          assert_equal "24000", assert_raises(Error) { c.fetch(forward, 1) }.sqlstate
          assert_equal [[[1]], [[3]]], [c.open_cursor(forward, [], 1).rows, c.open_scrollable(scrolled, [], 1).rows]
          c.query("ROLLBACK")

          assert_equal "24000", assert_raises(Error) { c.fetch_scrolled(scrolled, :first) }.sqlstate
          assert_equal [[[1], [2], [3]], nil], [c.execute(forward).rows, c.deallocate(scrolled)]
          c.query("DROP TABLE ENDED_CURSOR CASCADE")
          c.query("COMMIT")
        end
      end
    end
  end
end
