# frozen_string_literal: true

require "test_helper"
require_relative "../../server/live_server"

module Turborel
  module Client
    # What a connection names as it signs in, its database and its role,
    # and how the server tells of them, against a live server (RULES.md
    # R-TEST-8), skipped without one.
    class LiveLoginTest < Minitest::Test
      include TestSupport
      include LiveServer::Case

      # The settings of +query+ over the live server, as +user+, of the
      # database +path+ names.
      def settings(query, user: "ann", path: "")
        Settings.from_uri("turborel://#{user}@127.0.0.1:#{server.port}/#{path}?tls_mode=disable&#{query}") { nil }
      end

      # Verifies: [PROTOCOL Hello 'H'] tag 21 names the database, among those
      # the server serves, read as an identifier; one it does not serve
      # refused with 08004 before the user is proved.
      # Verifies: [PROTOCOL Capabilities] database and role granted, as every
      # connection asks them by default.
      # Verifies: [CLIENT The connection URI] the URI's path names the
      # database.
      def test_the_database_named
        sales = settings("", path: LiveServer::SALES).connect
        sales.query("CREATE SCHEMA KEPT")
        sales.query("CREATE TABLE KEPT.ONLY_IN_SALES (N INTEGER)")
        sales.query("COMMIT")

        assert_equal([true, true], %w[database role].map { sales.granted?(_1) })
        connect do |default|
          assert_fails([-103, "42000"]) { default.query("SELECT N FROM KEPT.ONLY_IN_SALES") }
        end
        sales.query("DROP SCHEMA KEPT CASCADE")
        sales.query("COMMIT")
        sales.disconnect
        refused = assert_fails([-919, "08004"]) { settings("", user: "nobody", path: "nosuch").connect }

        assert_match(/NOSUCH/, refused.message)
      end

      # Verifies: [PROTOCOL Opening a connection] tag 22's role set before
      # Ready, as SET ROLE would set it; one not granted refused with 0P000,
      # no connection made; a default role granted no more passed over,
      # told by a Notice of 01T03 before Ready.
      # Verifies: [PROTOCOL Reset 'W'] Reset sets the named role again.
      # Verifies: [PROTOCOL ChangeUser 'U'] tag 22 names the new session's
      # role.
      # Verifies: [CLIENT Connecting by settings] the setting role.
      def test_the_role_named
        connect do |ann|
          ann.query("CREATE ROLE CLERK")
          ann.query("GRANT CLERK TO BOB")
          ann.query("COMMIT")
          clerk = settings("role=clerk", user: "bob").connect
          clerk.reset

          assert_equal [["CLERK"]], clerk.query("VALUES CURRENT_ROLE").rows
          clerk.change_user("ann", Trust.new, role: "clerk")
          clerk.reset

          assert_equal [["CLERK"]], clerk.query("VALUES CURRENT_ROLE").rows
          clerk.disconnect
          assert_fails([-104, "0P000"]) { settings("role=nosuch", user: "bob").connect }
          passed_over(ann)
        end
      end

      # Verifies: [CLIENT Where settings come from] the setting range sent
      # as Hello's attribute range: a server that is no node of a cluster
      # refuses it, 08004; settings that name none connect, as every Hello
      # asks for range.
      # Verifies: [PROTOCOL Capabilities] range asked, and granted, by every
      # connection.
      def test_the_range_named
        refused = assert_fails([-919, "08004"]) { settings("range=1").connect }
        plain = settings("").connect

        assert_match(/range|cluster/, refused.message)
        assert plain.granted?(Protocol::Capabilities::RANGE)
        plain.disconnect
      end

      private

      # BOB's default role, CLERK, revoked: passed over at login and told.
      def passed_over(ann)
        ann.query("ALTER USER BOB DEFAULT ROLE CLERK")
        ann.query("REVOKE CLERK FROM BOB CASCADE")
        ann.query("COMMIT")
        bob = settings("", user: "bob").connect

        assert_equal [["01T03"], [[nil]]], [bob.take_notices.map(&:sqlstate), bob.query("VALUES CURRENT_ROLE").rows]
        bob.disconnect
        ann.query("ALTER USER BOB NO DEFAULT ROLE")
        ann.query("DROP ROLE CLERK CASCADE")
        ann.query("COMMIT")
      end
    end
  end
end
