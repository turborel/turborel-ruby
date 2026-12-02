# frozen_string_literal: true

require "test_helper"

require "active_record/connection_adapters/turborel_adapter"
require_relative "../support/refuser"

module ActiveRecord
  module ConnectionAdapters
    # The adapter's connection refused not to be tried again, SQLSTATE
    # 08T01, against a server of the test's own script on loopback.
    class TurborelRefusedTest < Minitest::Test
      # Verifies: [DESIGN] D2 a connection refused not to be tried again
      # is not made again by ActiveRecord's own retries: the server
      # reached once, its message given as it sent it.
      def test_refused_not_retried
        refuser = ::Turborel::Refuser.new
        url = "turborel://ann@127.0.0.1:#{refuser.port}/?tls_mode=disable&connect_timeout=5"
        adapter = TurborelAdapter.new(adapter: "turborel", url:)
        error = assert_raises(ConnectionNotEstablished) { adapter.connect! }

        assert_equal ::Turborel::Refuser::MESSAGE, error.message
        refute_predicate refuser, :another?
      end
    end
  end
end
