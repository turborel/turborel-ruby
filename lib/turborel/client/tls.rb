# frozen_string_literal: true

require "openssl"

module Turborel
  module Client
    # What a TLS connection's handshake gives a mechanism to bind itself to
    # [CLIENT Connecting]: the certificate the server presented, as DER,
    # and over TLS 1.3 its keying material of tls-exporter (RFC 9266 §2);
    # each +nil+ where there is none.
    TlsChannel = Data.define(:certificate, :exporter)

    # TLS for a client [CLIENT Connecting], by Ruby's openssl: the
    # authorities trusted are those of the files it is given, and the
    # platform's only when asked; the server's certificate is checked
    # against the name connected to. It takes TLS 1.3 alone unless told to
    # take TLS 1.2 too, and offers the key exchange groups it is given, in
    # order, those the platform's OpenSSL lacks left out, as an OpenSSL
    # before 3.5 lacks ML-KEM [CLIENT Versions and key exchange].
    module TLS
      # The label of the keying material tls-exporter binds (RFC 9266 §2).
      EXPORTER_LABEL = "EXPORTER-Channel-Binding"
      # Its bytes (RFC 9266 §2).
      EXPORTER_BYTES = 32
      # The protocol version that exports tls-exporter's keying material.
      TLS13 = "TLSv1.3"
      # What a client refused by a mode that verifies may do, named as the
      # settings name it, as a first connection of the default verify-full
      # meets it.
      TRUST_ADVICE = "name the PEM file of the authority that signed it by tls_roots, or trust the platform's by " \
                     "tls_system_roots, or choose a weaker tls_mode knowingly, as require, which encrypts " \
                     "without verifying"
      # The advice of a handshake whose certificate did not verify.
      CERTIFICATE_ADVICE = "; the server's certificate does not verify: trust the authority that signed it by " \
                           "tls_roots, or choose a weaker tls_mode knowingly, as require, which encrypts " \
                           "without verifying"
      # The advice of a server that answered the handshake with no TLS.
      NO_TLS_ADVICE = "; the server offers no TLS here: offer it by the server's SERVER.TLS, or connect over plain " \
                      "TCP knowingly, by tls_mode disable or prefer"
      # What OpenSSL says of a server that answered with no TLS.
      NO_TLS = /wrong version number|unexpected eof|packet length too long|record layer failure/i
      # The key exchange groups offered unless told, in order: the hybrid
      # of X25519 and ML-KEM-768 first, then the curves alone.
      GROUPS = %w[X25519MLKEM768 X25519 SECP256R1 SECP384R1].freeze
      # The groups tls_key_exchange may name.
      KNOWN_GROUPS = %w[X25519MLKEM768 SECP256R1MLKEM768 MLKEM768 MLKEM1024 X25519 SECP256R1 SECP384R1].freeze
      # The least version of TLS each of tls_least_version's takes.
      LEAST_VERSIONS = { tls13: OpenSSL::SSL::TLS1_3_VERSION, tls12: OpenSSL::SSL::TLS1_2_VERSION }.freeze

      # The groups +text+ names, by commas, in any case, in order; GROUPS
      # if +nil+.
      #
      # @param text [String, nil]
      # @return [Array<String>]
      # @raise [Error] SQLSTATE 08001 of a list of no group, of a name no
      #   group has, or of a group twice
      def self.groups_of(text)
        return GROUPS if text.nil?

        named = text.split(",", -1).map { _1.strip.upcase }
        why = trouble(named)
        raise Settings.invalid("tls_key_exchange names #{why}") if why

        named
      end

      # What is wrong with the groups +named+, if anything.
      #
      # @api private
      # @return [String, nil]
      def self.trouble(named)
        unknown = named.find { !KNOWN_GROUPS.include?(_1) }
        if named.empty? then "no group"
        elsif unknown then "#{unknown.empty? ? "an empty name" : unknown}, no group of #{KNOWN_GROUPS.join(", ")}"
        elsif named.uniq.size < named.size then "a group twice"
        end
      end

      # Whether the platform's OpenSSL has the key exchange group +group+.
      #
      # @param group [String]
      # @return [Boolean]
      def self.group_available?(group)
        OpenSSL::SSL::SSLContext.new.ecdh_curves = group
        true
      rescue OpenSSL::SSL::SSLError
        false
      end

      # Sets +context+ to take TLS from +least+, +:tls13+ or +:tls12+, and
      # offer the groups of +groups+ the platform's OpenSSL has, in order.
      #
      # @return [void]
      # @raise [Error] a connection failure if it has none of them
      def self.offering(context, least, groups)
        context.min_version = LEAST_VERSIONS.fetch(least)
        kept = groups.select { group_available?(_1) }
        if kept.empty?
          raise Error.connection_failure("TLS offers no key exchange group #{OpenSSL::OPENSSL_LIBRARY_VERSION} has")
        end

        context.ecdh_curves = kept.join(":")
      end

      # A context trusting the certificate authorities of the PEM file
      # +roots+ and, if +platform+, the platform's, as SSL_CERT_FILE and
      # SSL_CERT_DIR name them where set; presenting the certificate chain
      # of the PEM file +certificate+ and the key of +key+, where given,
      # for the mechanism certificate [CLIENT Connecting].
      #
      # @param roots [String, nil] a PEM file of authorities
      # @param platform [Boolean] whether the platform's are trusted too
      # @param certificate [String, nil] a PEM file of a certificate chain,
      #   the client's own first
      # @param key [String, nil] a PEM file of its private key
      # @param offer [Hash] +:least+, +:tls13+, TLS 1.3 alone, the default,
      #   or +:tls12+; +:groups+, the key exchange groups offered, GROUPS by
      #   default; +:identity+, an Identity held in memory, presented in
      #   place of the files
      # @return [OpenSSL::SSL::SSLContext]
      # @raise [Error] a connection failure if a file cannot be read, no
      #   authority is trusted, or no group offered is OpenSSL's
      def self.context(roots: nil, platform: false, certificate: nil, key: nil, **offer)
        context = OpenSSL::SSL::SSLContext.new
        offering(context, offer.fetch(:least, :tls13), offer.fetch(:groups, GROUPS))
        context.verify_mode = OpenSSL::SSL::VERIFY_PEER
        context.verify_hostname = true
        context.cert_store = store(roots, platform, offer.fetch(:verifying, "TLS"))
        presenting(context, offer[:identity], certificate, key)
        context
      rescue OpenSSL::OpenSSLError, SystemCallError, IOError => e
        raise Error.connection_failure("cannot make TLS: #{e.message}")
      end

      # The authorities trusted: one at least.
      #
      # @return [OpenSSL::X509::Store]
      def self.store(roots, platform, verifying = "TLS")
        unless roots || platform
          raise Error.connection_failure("no certificate authority is trusted, and #{verifying} verifies the " \
                                         "server's certificate: #{TRUST_ADVICE}, or disable, which is plain TCP")
        end

        store = OpenSSL::X509::Store.new
        platform_authorities(store) if platform
        authorities(roots).each { |authority| store.add_cert(authority) } if roots
        store
      end

      # Adds the platform's authorities to +store+: OpenSSL's, of the files
      # SSL_CERT_FILE and SSL_CERT_DIR name where either is set, else of its
      # own default file and directory; one there at least.
      #
      # @api private
      # @return [void]
      def self.platform_authorities(store)
        file = ENV.fetch(OpenSSL::X509::DEFAULT_CERT_FILE_ENV, nil)
        directory = ENV.fetch(OpenSSL::X509::DEFAULT_CERT_DIR_ENV, nil)
        unless file || directory
          file = OpenSSL::X509::DEFAULT_CERT_FILE
          directory = OpenSSL::X509::DEFAULT_CERT_DIR
        end
        unless File.file?(file.to_s) || (File.directory?(directory.to_s) && !Dir.empty?(directory.to_s))
          raise Error.connection_failure("cannot trust the platform's certificate authorities: it holds none")
        end

        store.set_default_paths
      end

      # The certificates of the PEM file +path+: one at least.
      #
      # @return [Array<OpenSSL::X509::Certificate>]
      def self.authorities(path)
        found = File.read(path).scan(/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m)
        raise Error.connection_failure("#{path} holds no certificate") if found.empty?

        found.map { |pem| OpenSSL::X509::Certificate.new(String(pem)) }
      end

      # Sets +context+ to present +identity+, if held, else the chain of the
      # file +certificate+ and +key+, if named.
      #
      # @return [void]
      def self.presenting(context, identity, certificate, key)
        return identity.present(context) if identity

        present(context, certificate, key) if certificate
      end

      # Sets +context+ to present the chain of +certificate+ and +key+, which
      # must be named.
      #
      # @return [void]
      def self.present(context, certificate, key)
        chain = authorities(certificate)
        context.cert = chain.first
        context.extra_chain_cert = chain.drop(1)
        raise Error.connection_failure("the client certificate #{certificate} is named without its key") unless key

        context.key = OpenSSL::PKey.read(File.read(key))
      end

      # The context of TLS by +mode+ [CLIENT TLS by mode], trusting and
      # presenting what +files+ name: none of +:disable+; of +:prefer+ and
      # +:require+ any certificate, the handshake's signatures checked
      # against its key; of +:verify_ca+ one signed by an authority
      # trusted, of any name; of +:verify_full+ one signed so and of the
      # server's name.
      #
      # @param mode [Symbol]
      # @param files [TlsFiles]
      # @return [OpenSSL::SSL::SSLContext, nil]
      # @raise [Error] a connection failure if a file cannot be read, a
      #   verifying mode is asked with no authority trusted, or a client
      #   certificate is named without its key
      def self.of_mode(mode, files)
        return nil if mode == :disable

        keyless!(files)
        return unverified(files) unless %i[verify_ca verify_full].include?(mode)

        context(roots: files.roots, platform: files.system_roots, certificate: files.certificate, key: files.key,
                least: files.least_version, groups: files.key_exchange, identity: files.identity,
                verifying: "tls_mode #{mode.to_s.tr("_", "-")}")
          .tap { |made| made.verify_hostname = mode == :verify_full }
      end

      # Refuses +files+ that name a client certificate without its key,
      # unless an identity is held in memory.
      #
      # @api private
      # @return [void]
      def self.keyless!(files)
        return unless files.certificate && !files.key && !files.identity

        raise Error.connection_failure("a client certificate is presented with its key, and none is named")
      end

      # A context of prefer and require: no certificate checked against an
      # authority, the client's presented where named.
      #
      # @return [OpenSSL::SSL::SSLContext]
      def self.unverified(files)
        context = OpenSSL::SSL::SSLContext.new
        offering(context, files.least_version, files.key_exchange)
        context.verify_mode = OpenSSL::SSL::VERIFY_NONE
        presenting(context, files.identity, files.certificate, files.key)
        context
      rescue OpenSSL::OpenSSLError, SystemCallError, IOError => e
        raise Error.connection_failure("cannot make TLS: #{e.message}")
      end

      # What a client whose handshake failed by +error+ may do [CLIENT TLS by
      # mode]: of a certificate that did not verify, trust its authority or
      # choose a weaker mode knowingly; of a server that answered with no
      # TLS, or closed unanswered, plain TCP by a mode chosen knowingly;
      # of another failure, nothing.
      #
      # @param error [Exception]
      # @return [String]
      def self.advice(error)
        text = error.message
        return CERTIFICATE_ADVICE if text.include?("certificate verify failed")
        return NO_TLS_ADVICE if [EOFError, Errno::ECONNRESET].any? { error.is_a?(_1) } || text.match?(NO_TLS)

        ""
      end

      # What the handshake of +ssl+ gives a mechanism to bind to.
      #
      # @param ssl [OpenSSL::SSL::SSLSocket]
      # @return [TlsChannel]
      def self.channel(ssl)
        exporter = ssl.export_keying_material(EXPORTER_LABEL, EXPORTER_BYTES, "") if ssl.ssl_version == TLS13
        TlsChannel.new(certificate: ssl.peer_cert&.to_der, exporter:)
      end
    end
  end
end
