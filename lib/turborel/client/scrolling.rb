# frozen_string_literal: true

module Turborel
  module Client
    # *(extension)* Scrollable cursors [CLIENT Prepared statements]: where
    # the server grants scroll, a prepared query's cursor opened
    # scrollable, read-only, and moved by an orientation before each fetch
    # [PROTOCOL Execute 'E'], [PROTOCOL Fetch 'F']. It stays open past its
    # last row, until it is closed or the transaction ends.
    module Scrolling
      # Opens the cursor numbered +cursor+ of +statement+, a query, with
      # +values+, scrollable, and gives at most +rows+ of its rows, all if
      # 0, as open_cursor_numbered does.
      #
      # @param statement [Statement]
      # @param values [Array]
      # @param rows [Integer]
      # @param cursor [Integer]
      # @return [Batch]
      # @raise [Error] a connection failure if scroll, or cursors for a
      #   number other than 0, was not granted; as open_cursor's
      def open_scrollable(statement, values = [], rows = 0, cursor: 0)
        needs(false, Protocol::Capabilities::SCROLL)
        needs(cursor.zero?, Protocol::Capabilities::CURSORS)
        stale_closed(statement)
        ends = @autocommit && @granted.include?(Protocol::Capabilities::FETCH_ENDS)
        execute_frame(statement, values, rows, ends, { attributes: carried_attributes, cursor:, scroll: true })
        cursor_kept(statement, cursor, batch, scrollable: true)
      end

      # Moves +statement+'s scrollable cursor numbered +cursor+ as
      # +orientation+ says, then gives at most +rows+ rows, the one moved to
      # first, all if 0: +:next+, +:prior+, +:first+, +:last+,
      # +[:absolute, j]+, the jth row, from the last if j is negative, or
      # +[:relative, j]+, j rows on, or back if negative. A move before the
      # first row or after the last gives none, +more+ false, the cursor
      # left there and open.
      #
      # @param statement [Statement]
      # @param orientation [Symbol, Array(Symbol, Integer)]
      # @param rows [Integer]
      # @param cursor [Integer]
      # @return [Batch]
      # @raise [Error] the server's: 42000 of a cursor not scrollable, it
      #   left open as it was; 24000 if it is not open; TB910 of an
      #   orientation none of those; a connection failure if scroll was not
      #   granted
      def fetch_scrolled(statement, orientation, rows = 1, cursor: 0)
        frame = Protocol::Requests.fetch(statement.number, rows:, cursor:, orientation:)
        needs(false, Protocol::Capabilities::SCROLL)
        needs(cursor.zero?, Protocol::Capabilities::CURSORS)
        send_frame(frame)
        batch
      end
    end
  end
end
