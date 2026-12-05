# frozen_string_literal: true

module Turborel
  module Client
    # The cursors a connection left open, so one its transaction's end
    # should have closed is closed before its statement is executed or
    # destroyed again. turboreld keeps a cursor, scrollable or forward,
    # after its transaction ends, its statement's next Execute refused with
    # 24000 "the cursor is open" until a Close (turborel#119). The driver so
    # sends that Close itself, and takes a 24000 of it, a cursor the server
    # did close, as closed.
    #
    # @api private
    module CursorsKept
      # SQLSTATE of a cursor in the wrong state, open or not.
      CURSOR_STATE = "24000"

      private

      # The count of transactions ended on the connection so far.
      def transactions_ended = @transactions_ended || 0

      # Notes that a transaction ended, as a reply said none is active
      # after one was.
      def transaction_ended
        @transactions_ended = transactions_ended + 1
      end

      # The cursors open, each [statement's number, cursor's number] to the
      # count of transactions ended as it was opened and whether it is
      # scrollable.
      def cursors_open = @cursors_open ||= {}

      # Notes +statement+'s cursor +cursor+ open after +batch+, while it has
      # more or is +scrollable+, which stays open past its last row; else
      # closed.
      def cursor_kept(statement, cursor, batch, scrollable: false)
        key = [statement.number, cursor] #: [Integer, Integer]
        kept = cursors_open[key]
        scrollable ||= kept ? kept.last : false
        open = scrollable || batch.more
        if open
          cursors_open[key] = [kept ? kept.first : transactions_ended, scrollable]
        else
          cursors_open.delete(key)
        end
        batch
      end

      # Notes +statement+'s cursor +cursor+ closed.
      def cursor_closed(statement, cursor) = cursors_open.delete([statement.number, cursor])

      # Closes each cursor of +statement+ left open across the end of its
      # transaction.
      def stale_closed(statement)
        stale = cursors_open.select do |(number, _), (ended, _)|
          number == statement.number && ended != transactions_ended
        end
        stale.each_key do |_, cursor|
          cursors_open.delete([statement.number, cursor])
          send_frame(Protocol::Requests.close(statement.number, cursor:))
          begin
            completion_reply
          rescue Error => e
            raise unless e.sqlstate == CURSOR_STATE
          end
        end
      end
    end
  end
end
