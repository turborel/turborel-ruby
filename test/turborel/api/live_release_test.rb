# frozen_string_literal: true

require "active_record/connection_adapters/turborel_adapter"
require "test_helper"
require_relative "../../server/live_server"

module Turborel
  # Server statements released as the program lets go of them (RULES.md
  # R-TEST-8), on a live server, skipped without one: 3000 prepared on one
  # connection, past SERVER.MAX_STATEMENTS of 1024, none refused TB918.
  class LiveReleaseTest < Minitest::Test
    include TestSupport
    include LiveServer::Case

    # How many statements each test prepares on its one connection.
    MANY = 3000

    def plain = Turborel.connect("turborel://ann@127.0.0.1:#{server.port}/?tls_mode=disable") { nil }

    # Verifies: [CLIENT Prepared statements] the plain API's statements
    # released as it lets go of them: exec_params's as it returns, a named
    # one by deallocate, a scrollable cursor's as it is closed, each of a
    # request on one connection.
    def test_the_plain_api_releases
      c = plain
      c.exec("CREATE TABLE RELEASED (N INTEGER)")
      c.exec("INSERT INTO RELEASED VALUES (1)")
      MANY.times do |i|
        assert_equal [[i + 1]], c.exec_params("SELECT N + #{i} FROM RELEASED WHERE N = ?", [1]).values
        c.prepare("each", "SELECT N + #{i} FROM RELEASED")
        c.deallocate("each")

        c.scroll("SELECT N + #{i} FROM RELEASED") { |cursor| assert_equal [i + 1], cursor.next }
      end
      c.exec("ROLLBACK")
      c.close
    end

    # Verifies: [CLIENT Prepared statements] a scrollable cursor dropped
    # unclosed, freed by the garbage collector, its cursor closed and its
    # statement released before the next prepare, the transaction going on.
    def test_a_cursor_dropped_unclosed
      c = plain
      c.exec("CREATE TABLE DROPPED (N INTEGER)")
      c.exec("INSERT INTO DROPPED VALUES (1)")
      MANY.times do |i|
        c.scroll("SELECT N + #{i} FROM DROPPED").next
        GC.start if (i % 200).zero?
      end

      assert_equal [[1]], c.exec_params("SELECT N FROM DROPPED WHERE N = ?", [1]).values
      c.exec("ROLLBACK")
      c.close
    end

    # Verifies: [DESIGN] D2 the ActiveRecord adapter's statements prepared
    # and kept, a statement_limit past the server's bound kept at 1000, the
    # one evicted released.
    def test_active_record_evicts
      ActiveRecord::Base.establish_connection(adapter: "turborel", host: "127.0.0.1", port: server.port,
                                              username: "ann", tls_mode: "disable", statement_limit: 5000)
      connection = ActiveRecord::Base.lease_connection
      MANY.times do |i|
        binds = [ActiveRecord::Relation::QueryAttribute.new("n", i, ActiveRecord::Type::Integer.new)]

        assert_equal [[2 * i]],
                     connection.exec_query("VALUES CAST(? AS INTEGER) + #{i}", "SQL", binds, prepare: true).rows
      end

      assert_equal 1000, connection.instance_variable_get(:@statements).length
    ensure
      ActiveRecord::Base.remove_connection
    end
  end
end
