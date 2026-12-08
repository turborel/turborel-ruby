# frozen_string_literal: true

require "socket"
require "test_helper"
require_relative "../../support/fake_server"

module Turborel
  module Client
    # Connecting by settings to one of several servers, against servers of
    # the test's own script.
    class FailoverTest < Minitest::Test
      include TestSupport

      def settings(uri) = Settings.from_uri(uri) { nil }

      # A server whose session tells SERVER_READ_ONLY +told+, or tells
      # nothing and answers the role query with +rows+, or fails it with
      # +failure+.
      def server(told: nil, rows: nil, failure: nil)
        FakeServer.new do |peer|
          peer.frame
          peer.status("SERVER_READ_ONLY", told) if told
          peer.ready
          if rows || failure
            peer.frame
            failure ? peer.error(*failure) : answer(peer, rows)
          end
          peer.frame
        end
      end

      def answer(peer, rows)
        peer.reply("D", Protocol::Writer.new.u32(1).flag(true).str("ROLE").raw("\x05\x0A\x00\x00\x00\x00".b).flag(false))
        writer = Protocol::Writer.new.u32(rows.size)
        rows.each { |row| Protocol::ValueWriter.row_values(writer, row) }
        peer.reply("B", writer)
        peer.complete
      end

      def at(server, target) = "turborel://ann@127.0.0.1:#{server.port}/?tls_mode=disable&target=#{target}"

      # Verifies: [CLIENT Several servers] the role told by SERVER_READ_ONLY:
      # read-only kept where it is asked, and read-write refused, the
      # connection left (08001).
      def test_the_role_told
        replica = server(told: "YES")
        connection = settings(at(replica, "read-only")).connect

        assert_equal :read_only, Role.of(connection)
        connection.terminate
        replica.join
        refused = server(told: "YES")
        error = assert_fails([-919, "08001"]) { settings(at(refused, "read-write")).connect }

        assert_equal "the server is read-only, and read-write is asked", error.message
      end

      # Verifies: [CLIENT Several servers] of a server that does not tell
      # it, the role read from INFORMATION_SCHEMA.REPLICAS, as its own
      # transaction: PRIMARY read-write, another read-only, no row unknown,
      # no such table a server alone, read-write.
      def test_the_role_asked
        [[[["PRIMARY  "]], :read_write], [[["REPLICA"]], :read_only], [[], :unknown]].each do |rows, role|
          fake = server(rows:)
          connection = settings(at(fake, "any")).connect
          connection.autocommit = false

          assert_equal [role, false], [Role.of(connection), connection.autocommit]
          connection.terminate
          fake.join
        end
        alone = server(failure: [-103, "42000", "no such table"])

        assert_equal "read-write", Role::WORDS.fetch(:read_write)
        connection = settings(at(alone, "read-write")).connect
        connection.terminate
        failing = server(failure: [-919, "08006", "gone"])
        assert_fails { settings(at(failing, "read-only")).connect }
      end

      # Verifies: [CLIENT Several servers] a server that cannot be reached
      # passed for the next; with none kept, a failure naming each address
      # and why (08001), 28000 if the last refused the user; of one server,
      # its own failure.
      def test_none_kept
        listener = TCPServer.new("127.0.0.1", 0)
        dead = listener.addr[1]
        listener.close
        live = server(told: "NO")
        connection = settings("turborel://ann@127.0.0.1:#{dead},127.0.0.1:#{live.port}/?tls_mode=disable").connect

        assert_equal "ANN", connection.authorization
        connection.terminate
        live.join
        both = assert_fails([-919, "08001"]) do
          settings("turborel://ann@127.0.0.1:#{dead},127.0.0.1:#{dead}/?tls_mode=disable").connect
        end

        assert_match(/\Ano server was kept: 127\.0\.0\.1 \(127\.0\.0\.1:#{dead}\): cannot connect: .*; 127\.0\.0\.1/,
                     both.message)
        assert_equal "08006", assert_fails {
          settings("turborel://ann@127.0.0.1:#{dead}/?tls_mode=disable").connect
        }.sqlstate
        refused = Failure.new(sqlcode: -919, sqlstate: "28000", message: "no", rule: nil, position: nil, active: false,
                              diagnostics: nil)

        assert_equal "28000", Settings.none_kept([["a", both.failure], ["b", refused]]).sqlstate
        assert_equal(["08001", "no server is named"], Settings.none_kept([]).then { [_1.sqlstate, _1.message] })
      end

      # Verifies: [CLIENT Several servers] a login refused with 08004, as of
      # a database opened again during it, is a refusal to connect again,
      # never credentials refused: the next host tried and kept; with none
      # kept, 08001, not 28000; of one server, its own 08004, the
      # connection not made.
      def test_a_login_refused_to_connect_again
        reopening = lambda do
          FakeServer.new do |peer|
            peer.frame
            peer.error(-919, "08004", "the database is opening again: connect again")
          end
        end
        first = reopening.call
        live = server(told: "NO")
        connection = settings("turborel://ann@127.0.0.1:#{first.port},127.0.0.1:#{live.port}/?tls_mode=disable").connect

        assert_equal "ANN", connection.authorization
        connection.terminate
        [first, live].each(&:join)
        again = Failure.new(sqlcode: -919, sqlstate: "08004", message: "connect again", rule: nil, position: nil,
                            active: false, diagnostics: nil)

        assert_equal "08001", Settings.none_kept([["a", again], ["b", again]]).sqlstate
        alone = reopening.call

        assert_fails([-919, "08004"]) { settings("turborel://ann@127.0.0.1:#{alone.port}/?tls_mode=disable").connect }
        alone.join
      end

      # Verifies: [PROTOCOL A refusal not to be retried] 08T01 at the first
      # host is given as the server told it, the host after it never tried.
      # Verifies: [CLIENT Several servers] 08T01 ends the connecting at once.
      def test_a_refusal_not_to_be_retried
        held = FakeServer.new do |peer|
          peer.frame
          peer.error(-919, "08T01", "the database is held")
        end
        listener = TCPServer.new("127.0.0.1", 0)
        uri = "turborel://ann@127.0.0.1:#{held.port},127.0.0.1:#{listener.addr[1]}/?tls_mode=disable"
        error = assert_fails([-919, "08T01"]) { settings(uri).connect }

        assert_equal "the database is held", error.message
        assert_nil(listener.accept_nonblock(exception: false).then { _1 == :wait_readable ? nil : _1 })
        listener.close
        held.join
      end

      # A server that refuses each of its first +refusals+ logins with
      # 08T02, as its database is opened again, and takes the next; its
      # port and the thread that gives the logins it took.
      def reopening(refusals)
        listener = TCPServer.new("127.0.0.1", 0)
        thread = Thread.new do
          Thread.current.report_on_exception = false
          times = []
          loop do
            socket = listener.accept
            times << Process.clock_gettime(Process::CLOCK_MONOTONIC)
            peer = FakeServer::Peer.new(socket)
            peer.frame
            if times.size <= refusals
              peer.error(-919, "08T02", "the database is being opened again")
              FakeServer.ended(socket)
              next
            end
            peer.ready
            peer.frame
            FakeServer.ended(socket)
            break times
          end
        ensure
          listener.close
        end
        [listener.addr[1], thread]
      end

      # Verifies: [CLIENT Several servers] a round of the hosts that kept
      # none, one refusing with 08T02, made again after a wait, each wait
      # twice the one before and at least as long as the round took, while
      # within the connect timeout; with connect_timeout=0 none made again;
      # a refusal past the timeout given as the server's own; a round the
      # clock measured as none still waiting 1 ms, then doubling.
      # Verifies: [PROTOCOL Errors and notices] 08T02, a login refused while
      # the database is opened again, passing once it is open.
      def test_a_reopening_server_is_tried_again
        port, thread = reopening(3)
        connection = settings("turborel://ann@127.0.0.1:#{port}/?tls_mode=disable&connect_timeout=10").connect
        connection.terminate

        assert_equal 4, thread.value.size
        once, refusing = reopening(5)

        assert_fails([-919, "08T02"]) do
          settings("turborel://ann@127.0.0.1:#{once}/?tls_mode=disable&connect_timeout=0").connect
        end
        always, still = reopening(1000)
        began = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        assert_fails([-919, "08T02"]) do
          settings("turborel://ann@127.0.0.1:#{always}/?tls_mode=disable&connect_timeout=1").connect
        end
        assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, :<, 1.5
        [refusing, still].each(&:kill)

        assert_equal [0.004, 0.006, 0.02, 0.001, 0.002],
                     [Settings.pause(0.0, 0.004), Settings.pause(0.003, 0.001), Settings.pause(0.006, 0.02),
                      Settings.pause(0.0, 0.0), Settings.pause(Settings.pause(0.0, 0.0), 0.0)]
      end

      # Verifies: [CLIENT Several servers] a server answering TBS01, its
      # store taken by a newer opener, or TBR04, a member removed from its
      # group, passed for the next host as one gone.
      def test_a_server_gone_passed_for_the_next
        %w[TBS01 TBR04].each do |state|
          gone = FakeServer.new do |peer|
            peer.frame
            peer.error(-917, state, "serves nothing more")
          end
          live = server(told: "NO")
          hosts = "127.0.0.1:#{gone.port},127.0.0.1:#{live.port}"
          connection = settings("turborel://ann@#{hosts}/?tls_mode=disable").connect

          assert_equal "ANN", connection.authorization, state
          connection.terminate
          [gone, live].each(&:join)
        end
      end

      # What a refusal of each SQLSTATE tells, as the server's would.
      TOLD = { "53100" => "the database waits for room",
               "08T05" => "the node serves the ranges 1, 2 and no default: name one, or a database" }.freeze

      # A server that refuses every login with +state+, 53100 unless told,
      # as its database waits for room; its listener and the thread that
      # counts the logins it refused.
      def out_of_room(state = "53100")
        listener = TCPServer.new("127.0.0.1", 0)
        logins = 0
        thread = Thread.new do
          Thread.current.report_on_exception = false
          loop do
            socket = listener.accept
            logins += 1
            told = TOLD.fetch(state, "#{state} told")
            FakeServer::Peer.new(socket).tap(&:frame).error(-917, state, told)
            FakeServer.ended(socket)
          end
        end
        [listener, -> { logins }, thread]
      end

      # Verifies: [CLIENT Several servers] a login refused with 53100, the
      # database waiting for room under STORAGE.MAX_BYTES, passed for the
      # next host, by its SQLSTATE at login alone; no round of the hosts
      # made again for it, though the connect timeout would allow one.
      def test_a_database_out_of_room_passed_for_the_next
        listener, logins, thread = out_of_room
        live = server(told: "NO")
        uri = "turborel://ann@127.0.0.1:#{listener.addr[1]},127.0.0.1:#{live.port}/?tls_mode=disable&connect_timeout=5"
        settings(uri).connect.terminate
        live.join
        refused = assert_fails([-919, "08001"]) do
          settings("turborel://ann@127.0.0.1:#{listener.addr[1]},127.0.0.1:1/?tls_mode=disable&connect_timeout=5")
            .connect
        end

        assert_equal 2, logins.call
        assert_match(/waits for room/, refused.message)
        thread.kill
        listener.close
      end

      # A server that refuses its one login with +state+, its detail
      # +detail+ if any, keeping the Hello it read.
      def refusing(state, detail = nil)
        FakeServer.new do |peer|
          peer.frame => [_, hello]
          body = Protocol::Writer.new.i32(-919).str(state).str("#{state} told").flag(false).flag(false).flag(false)
          body.u8(8).str(detail) if detail
          peer.reply("E", body)
          hello
        end
      end

      # Verifies: [PROTOCOL Capabilities] every Hello asks for range, whether
      # or not the settings name one.
      # Verifies: [CLIENT Where settings come from] the setting range, a
      # whole number from 1, from the URI or TURBOREL_RANGE, sent as the
      # attribute range in place of any of that name; 0, -1 or a word
      # refused (08001).
      def test_the_range_named
        plain = server(told: "NO")
        connection = settings("turborel://ann@127.0.0.1:#{plain.port}/?tls_mode=disable").connect
        connection.terminate
        plain.join
        hellos = [refusing("08004"), refusing("08004")]
        assert_fails([-919, "08004"]) do
          Settings.resolve(Sources.uri("turborel://ann@127.0.0.1:#{hellos[0].port}/?tls_mode=disable&range=3")) { nil }
                  .connect
        end
        environment = ->(name) { name == "TURBOREL_RANGE" ? "7" : nil }
        uri = Sources.uri("turborel://ann@127.0.0.1:#{hellos[1].port}/?tls_mode=disable")
        assert_fails([-919, "08004"]) { Settings.resolve(uri, &environment).connect }
        sent = hellos.map(&:join)

        assert(sent.all? { _1.include?(Protocol::Writer.new.str("range").to_s) })
        assert sent[0].end_with?(Protocol::Writer.new.str("range").str("3").to_s)
        assert sent[1].end_with?(Protocol::Writer.new.str("range").str("7").to_s)
        %w[0 -1 x].each { |wrong| assert_fails([-919, "08001"]) { settings("turborel://ann@h/?range=#{wrong}") } }
      end

      # Verifies: [CLIENT Several servers] a refusal of 08T03 whose detail
      # names a host and a port connected to next, at once, as far as three
      # times in a row; a fourth in a row, an 08T03 of no detail or of an
      # address of no port, a refusal like any other, the next host of the
      # settings tried; by SQLSTATE alone.
      def test_a_connection_sent_on_to_its_range
        live = server(told: "NO")
        third = refusing("08T03", "127.0.0.1:#{live.port}")
        second = refusing("08T03", "127.0.0.1:#{third.port}")
        first = refusing("08T03", "127.0.0.1:#{second.port}")
        settings("turborel://ann@127.0.0.1:#{first.port}/?tls_mode=disable&range=2").connect.terminate
        [first, second, third, live].each(&:join)
        unreached = TCPServer.new("127.0.0.1", 0)
        fourth = refusing("08T03", "127.0.0.1:#{unreached.addr[1]}")
        hops = [fourth]
        3.times { hops.unshift(refusing("08T03", "127.0.0.1:#{hops.first.port}")) }
        backup = server(told: "NO")
        hosts = "127.0.0.1:#{hops.first.port},127.0.0.1:#{backup.port}"
        settings("turborel://ann@#{hosts}/?tls_mode=disable").connect.terminate

        assert_nil(unreached.accept_nonblock(exception: false).then { _1 == :wait_readable ? nil : _1 })
        [*hops, backup].each(&:join)
        unreached.close
      end

      # Verifies: [CLIENT Several servers] 08T03 of no detail, or of an
      # address of no port, passed for the next host; the address an 08T03
      # names read as a host and a port, an IPv6 one in brackets.
      def test_sent_nowhere
        [nil, "w1"].each do |detail|
          bare = refusing("08T03", detail)
          backup = server(told: "NO")
          settings("turborel://ann@127.0.0.1:#{bare.port},127.0.0.1:#{backup.port}/?tls_mode=disable").connect.terminate
          [bare, backup].each(&:join)
        end

        assert_equal([Host.tcp("w1", 7422), Host.tcp("::1", 7500), nil, nil, nil],
                     ["w1:7422", "[::1]:7500", "w1", ":7422", ""].map { Settings.address(_1) })
      end

      # Verifies: [CLIENT Several servers] 08T05, a node of several ranges
      # and no default range, the connection naming no range and no
      # database, passed for the next host as any refusal, and the last
      # host's given as the server told it, its message naming the ranges;
      # 08T04 is no special refusal, passed for the next host alike; neither
      # a cause of a round made again.
      def test_a_node_of_several_ranges_and_no_default
        %w[08T05 08T04].each do |state|
          listener, logins, thread = out_of_room(state)
          live = server(told: "NO")
          hosts = "127.0.0.1:#{listener.addr[1]},127.0.0.1:#{live.port}"
          settings("turborel://ann@#{hosts}/?tls_mode=disable").connect.terminate
          live.join
          refused = assert_fails([-917, state]) do
            settings("turborel://ann@127.0.0.1:#{listener.addr[1]}/?tls_mode=disable&connect_timeout=5").connect
          end

          assert_equal [2, TOLD.fetch(state, "#{state} told")], [logins.call, refused.message]
          thread.kill
          listener.close
        end
      end

      # Verifies: [CLIENT TLS by mode] prefer: TLS if the server takes it,
      # else plain TCP, connecting again after a failed handshake.
      def test_prefer_connects_again_over_plain_tcp
        listener = TCPServer.new("127.0.0.1", 0)
        thread = Thread.new do
          Thread.current.report_on_exception = false
          listener.accept.close
          socket = listener.accept
          peer = FakeServer::Peer.new(socket)
          peer.frame
          peer.ready
          peer.frame
        ensure
          socket&.close
          listener.close
        end
        connection = settings("turborel://ann@127.0.0.1:#{listener.addr[1]}/?tls_mode=prefer").connect

        assert_equal :tcp, connection.target.kind
        connection.terminate
        thread.join
      end

      # Verifies: [CLIENT TLS by mode] each mode's TLS: none of disable; of
      # prefer and require no certificate checked; of verify-ca and
      # verify-full the authorities trusted, the name checked of
      # verify-full alone; a client certificate needing its key.
      def test_tls_by_mode
        files = TlsFiles.new(roots: nil, system_roots: true, certificate: nil, key: nil, server_name: nil,
                             least_version: :tls13, key_exchange: TLS::GROUPS, identity: nil)

        assert_nil TLS.of_mode(:disable, files)
        assert_equal OpenSSL::SSL::VERIFY_NONE, TLS.of_mode(:require, files).verify_mode
        assert_equal([OpenSSL::SSL::VERIFY_PEER, false],
                     TLS.of_mode(:verify_ca, files).then { [_1.verify_mode, _1.verify_hostname] })
        assert TLS.of_mode(:verify_full, files).verify_hostname
        assert_fails { TLS.of_mode(:verify_full, files.with(system_roots: false)) }
        assert_fails { TLS.of_mode(:prefer, files.with(certificate: "/no/cert.pem")) }
        assert_fails { TLS.of_mode(:prefer, files.with(certificate: "/no/cert.pem", key: "/no/key.pem")) }
      end

      # Verifies: [CLIENT TLS by mode] channel_binding require refuses,
      # before anything is proved, settings whose mechanism binds nothing or
      # a connection not over TLS (28000); a password over plain TCP refused
      # before it is sent.
      def test_channel_binding_required
        fake = FakeServer.new(&:rest)
        assert_fails([-919, "28000"]) do
          settings("turborel://ann@127.0.0.1:#{fake.port}/?tls_mode=disable&channel_binding=require").connect
        end
        fake.join
        other = FakeServer.new(&:rest)
        assert_fails([-919, "28000"]) do
          settings("turborel://ann:pw@127.0.0.1:#{other.port}/?tls_mode=disable").connect
        end
        other.join
      end

      # Verifies: [CLIENT Several servers] hosts tried in a random order for
      # each connection with load_balance=random, each once.
      def test_random_order
        first = server(told: "NO")
        second = server(told: "NO")
        uri = "turborel://ann@127.0.0.1:#{first.port},127.0.0.1:#{second.port}/?tls_mode=disable&load_balance=random"
        connection = settings(uri).connect

        assert_includes [first.port, second.port], connection.target.port
        connection.terminate
        used, unused = connection.target.port == first.port ? [first, second] : [second, first]
        used.join
        unused.instance_variable_get(:@listener).close
        assert_raises(IOError) { unused.join }
      end

      # Verifies: [CLIENT Connecting by settings] the user proved by SCRAM of
      # the password, else by the certificate named, else by trust.
      def test_the_proof_chosen
        tcp = Targets.tcp("127.0.0.1", 1)
        proof = ->(uri) { settings(uri).send(:proof, Host.tcp("127.0.0.1", 1), tcp) }

        assert_instance_of Scram, proof.call("turborel://ann:pw@127.0.0.1:1/?tls_mode=disable")
        assert_instance_of Certificate, proof.call("turborel://ann@127.0.0.1:1/?tls_certificate=/c.pem&tls_key=/k.pem")
        assert_instance_of Trust, proof.call("turborel://ann@127.0.0.1:1/")
      end

      # Verifies: [CLIENT TLS by mode] channel_binding disable and prefer
      # given to SCRAM as its binding.
      def test_channel_binding_given_to_scram
        bound = lambda do |mode|
          settings("turborel://ann:pw@127.0.0.1:1/?channel_binding=#{mode}")
            .send(:proof, Host.tcp("127.0.0.1", 1), Targets.tcp("127.0.0.1", 1)).instance_variable_get(:@binding)
        end

        assert_equal %i[disable prefer], %w[disable prefer].map(&bound)
      end

      # Verifies: [CLIENT Several servers] a server whose role cannot be
      # read passed over, its connection closed at once, with no Terminate.
      def test_a_role_unread_closes_the_connection
        failing = server(failure: [-301, "22000", "the role cannot be read"])

        assert_fails([-301, "22000"]) { settings(at(failing, "read-write")).connect }
        assert_equal [nil, ""], failing.join
      end
    end
  end
end
