# frozen_string_literal: true

require "openssl"

module Turborel
  module Client
    # A client certificate and its key held in memory [CLIENT A certificate
    # held in memory], as one read from the platform's keychain or given by
    # a credential helper, presented over TLS without a file. It proves the
    # user by the mechanism certificate as a file's does. No setting, URI,
    # service file or environment variable names one, as each is text a
    # program may show; and neither its inspect nor any failure shows the
    # key.
    class Identity
      # The identity of +chain+, PEM of the certificate chain, the client's
      # own first, and +key+, PEM of its private key, PKCS #8, PKCS #1 or
      # SEC1.
      #
      # @param chain [String]
      # @param key [String]
      # @return [Identity]
      # @raise [Error] SQLSTATE 08001 of a chain of no certificate, a
      #   certificate not of X.509, a key that cannot be read, or a key that
      #   is not the certificate's
      def self.from_pem(chain, key)
        pems = chain.scan(/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m)
        new(pems.map { certificate(String(_1)) }, private_key(key))
      end

      # The identity of +chain+, each certificate as DER, the client's own
      # first, and +key+, its private key as DER.
      #
      # @param chain [Array<String>]
      # @param key [String]
      # @return [Identity]
      # @raise [Error] as from_pem's
      def self.from_der(chain, key) = new(chain.map { certificate(_1) }, private_key(key))

      # The certificate +bytes+ is, PEM or DER.
      #
      # @api private
      def self.certificate(bytes)
        OpenSSL::X509::Certificate.new(bytes)
      rescue OpenSSL::X509::CertificateError
        raise Settings.invalid("a certificate held in memory is not of X.509")
      end

      # The private key +bytes+ is, PEM or DER, never shown.
      #
      # @api private
      def self.private_key(bytes)
        OpenSSL::PKey.read(bytes)
      rescue OpenSSL::PKey::PKeyError, ArgumentError
        raise Settings.invalid("the private key held in memory cannot be read")
      end

      # An identity of +certificates+, the client's own first, and +key+,
      # checked to be the key of the first.
      #
      # @param certificates [Array<OpenSSL::X509::Certificate>]
      # @param key [OpenSSL::PKey::PKey]
      # @raise [Error] SQLSTATE 08001 of no certificate, a key not the
      #   first's, or a first certificate expired, as the server's handshake
      #   would refuse it
      def initialize(certificates, key)
        own = certificates.first
        raise Settings.invalid("a certificate chain held in memory holds no certificate") unless own

        subject = own.subject.to_s(OpenSSL::X509::Name::RFC2253)
        unless own.check_private_key(key)
          raise Settings.invalid("the private key held in memory is not the key of the certificate of #{subject}")
        end

        expires = own.not_after
        if expires && expires < Time.now
          raise Settings.invalid("the client certificate of #{subject} expired at " \
                                 "#{expires.utc.strftime("%Y-%m-%d %H:%M:%S UTC")}")
        end

        @certificates = certificates.freeze
        @key = key
      end

      # Sets +context+ to present it.
      #
      # @param context [OpenSSL::SSL::SSLContext]
      # @return [void]
      def present(context)
        context.cert = @certificates.first
        context.extra_chain_cert = @certificates.drop(1)
        context.key = @key
      end

      # @return [String] the certificate's subject, never the key
      def inspect = "#<#{self.class.name} #{@certificates.first&.subject}>"
    end
  end
end
