# frozen_string_literal: true

module Turborel
  module Client
    # What keeps a cancel to the statement it was meant for (RULES.md D18):
    # a Cancel names the session alone, and the server cancels whatever the
    # session runs as it arrives, so one sent after its statement ended
    # would cancel the next. Each request the connection sends takes the
    # next number. A Canceller is bound to the request running as it is
    # made, or else the next one sent, and sends its Cancel only while that
    # request is the last sent and has not ended; while a Cancel is on its
    # way, until the server has closed its connection, having applied it,
    # no request is sent. So a Cancel reaches its own statement or none.
    #
    # @api private
    class CancelGate
      def initialize
        @lock = Mutex.new
        @done = ConditionVariable.new
        @sent = 0
        @running = false
        @cancelling = false
      end

      # Takes a request about to be sent: waits while a Cancel is on its
      # way, then numbers it, unless +fresh+ is false, as of the frames of
      # a copy under way, which go on the request that began it.
      #
      # @param fresh [Boolean]
      # @return [void]
      def sending(fresh)
        return unless fresh

        @lock.synchronize do
          @done.wait(@lock) while @cancelling
          @sent += 1
          @running = true
        end
      end

      # Takes the end of the request last sent, its outcome read.
      #
      # @return [void]
      def ended
        @lock.synchronize { @running = false }
      end

      # @return [Integer] the number of the request running now, or else
      #   of the next one sent
      def bound = @lock.synchronize { @running ? @sent : @sent + 1 }

      # Runs the block, which sends a Cancel, if the request numbered
      # +number+ is the last sent and has not ended, no request sent until
      # it returns.
      #
      # @param number [Integer]
      # @return [Boolean] whether the block ran
      def cancels?(number)
        @lock.synchronize do
          return false unless @running && @sent == number && !@cancelling

          @cancelling = true
        end
        begin
          yield
        ensure
          @lock.synchronize do
            @cancelling = false
            @done.broadcast
          end
        end
        true
      end
    end
  end
end
