# frozen_string_literal: true

require "test_helper"
require_relative "../../server/live_server"

module Turborel
  module Client
    # Cancels from timers beside a pool's other callers (RULES.md R-TEST-8,
    # D18), on a live server, skipped without one.
    class LiveCancelTest < Minitest::Test
      include TestSupport
      include LiveServer::Case

      # How long the callers run, in seconds.
      RUN_FOR = 10
      # What each caller runs, a few milliseconds of work.
      WORK = "SELECT COUNT(*) FROM TIMED A, TIMED B"

      def settings = Settings.from_uri("turborel://ann@127.0.0.1:#{server.port}/?tls_mode=disable") { nil }

      # Verifies: [CLIENT Running statements] a canceller bound to the
      # statement it was made before, fired by a timer within 3 ms, often
      # after the statement ended and its connection went back to the pool:
      # in a pool of 2, of callers that time out beside callers with no
      # deadline, no caller with no deadline ever fails TB920, while timed
      # statements are cancelled.
      def test_a_late_cancel_cancels_no_other_statement
        connect do |c|
          c.query("CREATE TABLE TIMED (N INTEGER)")
          c.query("INSERT INTO TIMED VALUES #{(1..200).map { "(#{_1})" }.join(", ")}")
          c.query("COMMIT")
        end
        pool = Pool.new(settings, PoolConfig.default.with(max: 2, max_idle: 2))
        tally = Hash.new(0)
        lock = Mutex.new
        ends = Process.clock_gettime(Process::CLOCK_MONOTONIC) + RUN_FOR
        callers = [true, true, false, false].map do |timed|
          Thread.new { called(pool, timed, ends) { |key| lock.synchronize { tally[key] += 1 } } }
        end
        callers.each(&:join)

        assert_equal 0, tally[:innocent_cancelled]
        assert_operator tally[:innocent], :>, 100
        assert_operator tally[:timed_cancelled], :>, 0
      end

      private

      # Runs WORK on a connection of +pool+ until +ends+, each told to the
      # block: of a +timed+ caller, with a timer that cancels it within 3
      # ms, the connection given back as the statement ends, the timer
      # joined only at the end.
      def called(pool, timed, ends)
        timers = []
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < ends
          pooled = pool.get
          connection = pooled.connection
          if timed
            canceller = connection.canceller
            timers << Thread.new { sleep(rand * 0.003) and canceller.cancel }
          end
          yield ran(connection, timed)
          pooled.release
          # The others take their turn, as callers of a server would.
          sleep 0.0005
        end
        timers.each(&:join)
      end

      # The outcome of WORK on +connection+, by whether it was +timed+.
      def ran(connection, timed)
        connection.query(WORK)
        timed ? :timed : :innocent
      rescue Error => e
        raise unless e.sqlstate == "TB920"

        timed ? :timed_cancelled : :innocent_cancelled
      end
    end
  end
end
