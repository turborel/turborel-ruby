# frozen_string_literal: true

require "socket"

module Turborel
  module Client
    # What a server is to a connection's session [CLIENT Several servers]:
    # +:read_write+ if it takes changes, a server alone or its group's
    # primary; +:read_only+ if it takes none, a replica following its
    # group; +:unknown+ of a replica whose role the session cannot see.
    module Role
      # The query of a server's own role in its group.
      ROLE_QUERY = "SELECT ROLE FROM INFORMATION_SCHEMA.REPLICAS WHERE IS_SELF = 'YES'"
      # The session status of whether the server takes no changes.
      SERVER_READ_ONLY = "SERVER_READ_ONLY"
      # The SQLSTATE classes of a table that does not exist, as a server
      # alone answers ROLE_QUERY.
      NO_SUCH_TABLE = %w[2A 42].freeze
      # Each role in words.
      WORDS = { read_write: "read-write", read_only: "read-only", unknown: "of a role this session cannot see" }.freeze

      # The role of +connection+'s server, as its session sees it: as its
      # session status SERVER_READ_ONLY last told it, if the server tells
      # it; else asked, the query its own transaction.
      #
      # @param connection [Connection]
      # @return [Symbol]
      # @raise [Error] a connection failure; the query's, but of a server
      #   alone
      def self.of(connection)
        told = connection.setting(SERVER_READ_ONLY)
        return told == "YES" ? :read_only : :read_write if told

        answer(connection)
      end

      # The role the query shows.
      def self.answer(connection)
        rows = asked(connection)
        return :read_write unless rows
        return :unknown if rows.empty?

        rows.first.first.to_s.rstrip == "PRIMARY" ? :read_write : :read_only
      end

      # The rows of ROLE_QUERY, asked as its own transaction; +nil+ of a
      # server alone, which has no REPLICAS.
      def self.asked(connection)
        autocommit = connection.autocommit
        connection.autocommit = true
        begin
          queried(connection)
        ensure
          connection.autocommit = autocommit
        end
      end

      # The rows of ROLE_QUERY; +nil+ of a server alone.
      def self.queried(connection)
        outcome = connection.query(ROLE_QUERY)
        none = [] #: Array[Array[value]]
        outcome.is_a?(Rows) ? outcome.rows : none
      rescue Error => e
        raise unless NO_SUCH_TABLE.any? { |c| e.sqlstate.start_with?(c) }

        nil
      end
    end

    # Connecting as Settings say, to one of several servers [CLIENT
    # Several servers]: each host tried in the order given, or in an order
    # drawn at random for each connection, and each address a host's name
    # resolves to in turn, every step within the connect timeout. A server
    # reached, logged in to and of the role asked is kept; another is left
    # and the next tried.
    class Settings
      # A connection to the first server, of the hosts in the order the
      # settings say, that can be reached, logs the user in and is of the
      # role asked [CLIENT Connecting by settings].
      #
      # @return [Connection]
      # A round of the hosts that kept none, one refusing as its database
      # is opened again, or as a replica's database made anew awaits its
      # group's state, SQLSTATE 08T02, is made again after a wait: each
      # wait twice the one before and at least as long as the round took,
      # while it ends within the connect timeout from the first round's
      # start; with no connect timeout, never [CLIENT Several servers].
      #
      # @return [Connection]
      # @raise [Error] a refusal not to be retried, SQLSTATE 08T01, as the
      #   server told it, no host after it tried; the one server's failure,
      #   if there was one, the last round's; else
      #   SQLSTATE 08001 saying why each was not kept, 28000 where the last
      #   refused the user; 28000 before any connection of a channel
      #   binding required that cannot be
      def connect
        began = Settings.now
        wait = 0.0
        loop do
          started = Settings.now
          kept, tried = round
          return kept if kept

          wait = Settings.pause(wait, Settings.now - started)
          raise Settings.none_kept(tried) unless again?(tried, Settings.now - began, wait)

          sleep(wait)
        end
      end

      # The shortest wait between rounds, in seconds.
      FLOOR = 0.001

      # The most times a connection is sent on by 08T03 in a row.
      SENDS = 3
      # The connection attribute naming the range a connection is for.
      RANGE = "range"

      # The host the address of a refusal of SQLSTATE 08T03 names, its
      # detail, a host and a port, an IPv6 address in brackets; +nil+ of
      # another refusal, or of a detail that is no such address.
      #
      # @api private
      # @param failure [Failure]
      # @return [Host, nil]
      def self.sent_to(failure)
        failure.sqlstate == Error::SENT_ON_SQLSTATE ? address(failure.diagnostics&.detail.to_s) : nil
      end

      # The host +text+ names, a host and a port, an IPv6 address in
      # brackets; +nil+ of no port or an empty host.
      #
      # @api private
      # @return [Host, nil]
      def self.address(text)
        name, colon, port = text.rpartition(":")
        number = unsigned(port, 65_535) unless colon.empty?
        name = name[1...-1].to_s if name.start_with?("[") && name.end_with?("]")
        Host.tcp(name, number) if number && !name.empty?
      end

      # @api private
      # @return [Float] seconds of the monotonic clock, high resolution
      def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      # The wait before the next round, after one that took +round+ and the
      # wait +before+: twice it, or the round's time if that is longer, and
      # never less than FLOOR, so a round the clock measured as none does
      # not make the rounds spin.
      #
      # @api private
      # @return [Float]
      def self.pause(before, round) = [before * 2, round, FLOOR].max

      # Whether a login refused as its database is opened again, or as a
      # replica's database made anew awaits its group's state, SQLSTATE
      # 08T02, is among +tried+.
      #
      # @api private
      # @return [Boolean]
      def self.reopening?(tried) = tried.any? { |_, failure| failure.sqlstate == Error::REOPENING_SQLSTATE }

      # Whether the round that +tried+ is made again after waiting +pause+,
      # +spent+ seconds after the first began: one host refused for a
      # reopen, and the wait ends within the connect timeout.
      #
      # @api private
      # @return [Boolean]
      def again?(tried, spent, pause)
        limit = connect_timeout
        !limit.nil? && spent + pause < limit && Settings.reopening?(tried)
      end

      # One round of the hosts, in the order the settings say: a connection
      # kept, or none and each failure in turn. A local socket uses no TLS,
      # so settings of local hosts alone need no authority trusted.
      #
      # @api private
      # @return [Array(Connection, nil), Array(nil, Array)]
      def round
        order = load_balance == :random ? hosts.shuffle(random: Random.new) : hosts
        context = hosts.all?(&:local?) && range.nil? ? nil : TLS.of_mode(tls_mode, tls)
        tried = [] #: Array[[String, Failure]]
        order.each do |host|
          kept = first_of(host, context, tried)
          return [kept, tried] if kept
        end
        [nil, tried]
      end

      # The failure of a connection none of +tried+ gave.
      #
      # @api private
      # @return [Error]
      def self.none_kept(tried)
        return Error.new(tried.first.last) if tried.size == 1

        refused = tried.last&.last&.sqlstate.to_s.start_with?("28")
        message = if tried.empty? then "no server is named"
                  else "no server was kept: #{tried.map { |at, failure| "#{at}: #{failure.message}" }.join("; ")}"
                  end
        Error.of(Error::CONNECTION_FAILURE_SQLCODE, refused ? Error::INVALID_AUTHORIZATION_SQLSTATE : UNABLE_TO_CONNECT,
                 message)
      end

      private

      # The first connection to one of +host+'s targets, each failure kept
      # in +tried+; +nil+ if none. A refusal not to be retried, 08T01, is
      # given at once, no target nor host after it tried.
      def first_of(host, context, tried)
        targets(host, context).each do |label, target|
          return attempt(host, target)
        rescue Error => e
          begin
            return followed(e, context)
          rescue Error => failed
            raise if failed.sqlstate == Error::NOT_RETRIED_SQLSTATE

            tried << [label, failed.failure]
          end
        end
        nil
      end

      # A connection to the node +error+ sends it on to, if a refusal of
      # SQLSTATE 08T03 naming one, sent on again as far as SENDS times, each
      # reached as a host of the settings is (Turborel's RULES.md D3610).
      #
      # @return [Connection]
      # @raise [Error] the last refusal, +error+ itself if it sends nowhere
      def followed(error, context)
        SENDS.times do
          host = Settings.sent_to(error.failure)
          raise error unless host

          targets(host, context).map(&:last).each do |target|
            return attempt(host, target)
          rescue Error => e
            error = e
          end
        end
        raise error
      end

      # The targets of +host+, each named: its local socket, or each address
      # its name resolves to, over TLS of +context+ if any, the server's
      # certificate of server_name, else the host's.
      def targets(host, context)
        return [[host.path.to_s, Targets.local(host.path.to_s)]] if host.local?

        server = tls.server_name || host.name.to_s
        addresses(host).map do |label, address|
          [label, address.is_a?(Error) ? address : target_of(address, host.port, server, context)]
        end
      end

      # The target of +address+ and +port+: over TLS of +context+, the
      # server's certificate of +server+, if there is a context.
      def target_of(address, port, server, context)
        at = port || DEFAULT_PORT
        context ? Targets.tls(address, at, server_name: server, context:) : Targets.tcp(address, at)
      end

      # Each address +host+'s name resolves to, named; or why none.
      def addresses(host)
        Addrinfo.getaddrinfo(host.name.to_s, host.port, nil, :STREAM).map(&:ip_address).uniq.map do |ip|
          shown = ip.include?(":") ? "[#{ip}]:#{host.port}" : "#{ip}:#{host.port}"
          ["#{host.name} (#{shown})", ip]
        end
      rescue SocketError => e
        [["#{host.name}:#{host.port}", Error.connection_failure("cannot resolve the name: #{e.message}")]]
      end

      # A connection to +host+ over +target+, logged in and of the role
      # asked; under prefer, over plain TCP if TLS cannot be begun.
      def attempt(host, target)
        raise target if target.is_a?(Error)

        timeouts = Timeouts.new(connect: connect_timeout, read: nil)
        stream, channel, reached = if tls_mode == :prefer
                                     Transport.preferring(target,
                                                          timeouts.connect)
                                   else
                                     opened(target,
                                            timeouts)
                                   end
        connection = logged_in(host, reached, [stream, channel], timeouts)
        of_role(connection)
        connection
      rescue Error
        connection ? connection.abandon : stream&.close
        raise
      end

      # A stream to +target+, its channel, and +target+.
      def opened(target, timeouts)
        stream, channel = Transport.open(target, timeouts.connect)
        [stream, channel, target]
      end

      # The connection over +opened+, a stream and its channel, logged in
      # as the user, proved as the settings say.
      def logged_in(host, target, opened, timeouts)
        stream, channel = opened
        mechanism = proof(host, target)
        Client.clear(mechanism) if target.kind == :tcp
        mechanism.bind(channel) if channel
        connection = Connection.new(stream, target, timeouts)
        connection.log_in(user, mechanism, offer)
        connection
      end

      # What proves the user at +host+ over +target+: a password by SCRAM;
      # with none, the certificate named or held in memory, else trust.
      def proof(host, target)
        mechanism = proving(password_for(host), target.kind == :tls)
        if channel_binding == :require && !(mechanism.is_a?(Scram) && target.kind == :tls)
          raise Error.of(Error::CONNECTION_FAILURE_SQLCODE, Error::INVALID_AUTHORIZATION_SQLSTATE,
                         "channel binding is required: SCRAM over TLS alone binds one")
        end
        mechanism
      end

      # The mechanism of +password+ by SCRAM, bound as binding_for says of
      # TLS if +over_tls+; with none, of the certificate named or held in
      # memory, else trust.
      def proving(password, over_tls)
        return Scram.new(password, binding: binding_for(true, over_tls), cache: key_cache) if password

        tls.certificate || tls.identity ? Certificate.new : Trust.new
      end

      # What a connection of the settings asks for: every capability but
      # compression, the program's name as the attribute application, the
      # range named as the attribute range, and the database and role named.
      def offer
        name = application_name
        offer = name ? Offers.attribute(Offers.default, APPLICATION, name) : Offers.default
        offer = ranged(offer) if range
        offer.with(database:, role:)
      end

      # +offer+, carrying the attribute range, the range named, in place of
      # any of that name.
      def ranged(offer)
        others = offer.attributes.reject { |name, _| name == RANGE }
        Offers.attribute(offer.with(attributes: others), RANGE, range.to_s)
      end

      # Refuses +connection+, ended, if its server is not of the role asked
      # (SQLSTATE 08001).
      def of_role(connection)
        return if target == :any

        found = Role.of(connection)
        return if found == target

        connection.abandon
        raise Settings.invalid("the server is #{Role::WORDS.fetch(found)}, and #{Role::WORDS.fetch(target)} is asked")
      end
    end
  end
end
