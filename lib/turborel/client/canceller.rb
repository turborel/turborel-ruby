# frozen_string_literal: true

module Turborel
  module Client
    # What cancels the statement a connection runs, from any thread
    # [CLIENT Running statements]: the cancel key Ready gave, sent as the
    # first and only message of a connection of its own [PROTOCOL Cancel
    # 'Z']. One a connection makes is bound to the request it runs then,
    # or else the next it sends, and cancels that one or none (RULES.md
    # D18).
    class Canceller
      # A canceller of the session reached at +target+ by +key+; bound to
      # the request numbered +number+ of +gate+'s connection, if given.
      #
      # @param target [Target]
      # @param key [String] the 16 bytes of the cancel key
      # @param gate [CancelGate, nil]
      # @param number [Integer]
      def initialize(target, key, gate = nil, number = 0)
        @target = target
        @key = key
        @gate = gate
        @number = number
      end

      # Cancels the statement it is bound to, if it still runs, waiting at
      # most +within+ seconds for each step, 10 unless told; its connection
      # sends nothing until the server has applied it. Of a statement that
      # has ended, or one not yet begun, nothing is sent.
      #
      # @param within [Numeric]
      # @return [Boolean] whether a Cancel was sent
      # @raise [Error] a connection failure if the server cannot be
      #   reached, or does not close in time
      def cancel(within = CANCEL_WITHIN)
        gate = @gate
        return gate.cancels?(@number) { sent(within) } if gate

        sent(within)
        true
      end

      # Never the key.
      #
      # @return [String]
      def inspect = "#<#{self.class.name}>"

      private

      # Sends the Cancel, the server's close waited for.
      def sent(within)
        stream, = Transport.open(@target, within)
        begin
          stream.write_all(Protocol::Requests.cancel(@key))
          # The server closes it, saying nothing.
          stream.read_to_end(Protocol::Frame::HEADER_BYTES)
        ensure
          stream.close
        end
        nil
      end
    end
  end
end
