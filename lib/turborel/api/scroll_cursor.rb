# frozen_string_literal: true

module Turborel
  # A query's scrollable cursor, of the plain API (RULES.md D2): it begins
  # before its first row, and each move gives the row it moves to, an Array
  # of its values, or +nil+ off either end, where it stays. Where the
  # server grants scroll, it is the server's scrollable cursor, read-only,
  # each move a Fetch of one row [CLIENT Prepared statements]; elsewhere the
  # query's rows are read whole as it opens and moved over in memory, its
  # statement destroyed at once. A server's cursor dropped unclosed is
  # destroyed, with its statement, once the garbage collector frees it,
  # before the connection next prepares, executes or queries.
  class ScrollCursor
    # @return [Array<String>] its columns' names
    attr_reader :fields

    # A cursor of +sql+, with +params+, over +client+, a Client::Connection.
    #
    # @api private
    def initialize(client, sql, params)
      @client = client
      @statement = client.prepare(sql)
      @fields = @statement.columns.map(&:name)
      @server = client.granted?(Protocol::Capabilities::SCROLL)
      opened(params)
    end

    # A finalizer that gives +client+ the statement numbered +number+ as
    # dropped, holding neither the cursor nor its statement.
    #
    # @api private
    # @return [Proc]
    def self.dropping(client, number) = ->(_id) { client.dropped(number) }

    # @return [Array, nil] the next row
    def next = moved(:next, 0)

    # @return [Array, nil] the row before
    def prior = moved(:prior, 0)

    # @return [Array, nil] the first row
    def first = moved(:first, 0)

    # @return [Array, nil] the last row
    def last = moved(:last, 0)

    # @param row [Integer] from 1, or from the last if negative
    # @return [Array, nil] that row
    def absolute(row) = moved(:absolute, row)

    # @param rows [Integer] on, or back if negative
    # @return [Array, nil] the row that many on
    def relative(rows) = moved(:relative, rows)

    # Closes it, and destroys its statement.
    #
    # @return [void]
    def close
      return if @closed || @client.lost?

      @closed = true
      return unless @server

      ObjectSpace.undefine_finalizer(self)
      @client.close(@statement)
      @client.deallocate(@statement)
    end

    private

    # Opens the cursor, the statement destroyed if it cannot be.
    def opened(params)
      if @server
        open_scrollable(params)
        ObjectSpace.define_finalizer(self, ScrollCursor.dropping(@client, @statement.number))
      else
        read_whole(params)
      end
    rescue Error
      @client.deallocate(@statement) unless @client.lost?
      raise
    end

    # Opens the server's cursor; the first row it sends kept, given by the
    # first move to it, as the cursor here begins before it.
    def open_scrollable(params)
      @kept = @client.open_scrollable(@statement, params, 1).rows.first
      @before = true
    end

    # Reads every row, the statement destroyed after.
    def read_whole(params)
      outcome = @client.execute(@statement, params)
      @rows = outcome.is_a?(Client::Rows) ? outcome.rows : []
      @at = 0
      @client.deallocate(@statement)
    end

    # The row the move +name+, by +offset+ of ABSOLUTE and RELATIVE,
    # moves to.
    def moved(name, offset)
      raise Error.misused("the cursor is closed") if @closed

      @server ? on_server(name, offset) : in_memory(name, offset)
    end

    # The row the server's cursor moves to, the cursor there on the first
    # row while this one is before it: from before the first row, NEXT
    # gives that row, PRIOR none, and RELATIVE j the jth row.
    def on_server(name, offset)
      if @before
        @before = false
        return @kept if name == :next

        name, offset = before_first(name, offset)
      end
      fetched(name, offset)
    end

    # The move from before the first row of +name+ and +offset+, as the
    # server's cursor on that first row takes it.
    def before_first(name, offset)
      case name
      when :prior then [:absolute, 0]
      when :relative then [:absolute, [offset, 0].max]
      else [name, offset]
      end
    end

    # The one row a Fetch moved by +name+ and +offset+ gives, if any.
    def fetched(name, offset)
      far = [name, offset] #: [Symbol, Integer]
      @client.fetch_scrolled(@statement, %i[absolute relative].include?(name) ? far : name, 1).rows.first
    end

    # The row the rows read move to, from the place +@at+: 0 before the
    # first, and one past the last after it.
    def in_memory(name, offset)
      count = @rows.size
      @at = place(name, offset, count).clamp(0, count + 1)
      @rows[@at - 1] if @at.between?(1, count)
    end

    # The place +name+ and +offset+ move to among +count+ rows.
    def place(name, offset, count)
      case name
      when :next then @at + 1
      when :prior then @at - 1
      when :first then 1
      when :last then count
      when :absolute then offset.negative? ? count + offset + 1 : offset
      else @at + offset
      end
    end
  end
end
