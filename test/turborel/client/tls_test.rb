# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require_relative "../../server/live_server"

module Turborel
  module Client
    # A client's TLS.
    class TLSTest < Minitest::Test
      include TestSupport

      # Verifies: [CLIENT Connecting] TLS trusts the authorities of a file,
      # the platform's, or both, and verifies the server's certificate and
      # name; one of neither is refused, and so is a file that holds no
      # certificate or cannot be read.
      def test_contexts
        Dir.mktmpdir do |dir|
          files = LiveServer::Certificates.write(dir)
          context = TLS.context(roots: files[:ca], platform: true)

          assert_equal OpenSSL::SSL::VERIFY_PEER, context.verify_mode
          assert context.verify_hostname
          assert_fails { TLS.context }
          assert_fails { TLS.context(roots: files[:server_key]) }
          assert_fails { TLS.context(roots: File.join(dir, "none.pem")) }
        end
      end

      # Verifies: [CLIENT Connecting] certificate: a context presenting the
      # chain of one PEM file and the key of another, both named.
      def test_presenting
        Dir.mktmpdir do |dir|
          files = LiveServer::Certificates.write(dir)
          context = TLS.context(roots: files[:ca], certificate: files[:client], key: files[:client_key])

          assert_equal "/CN=ANN", context.cert.subject.to_s
          assert_kind_of OpenSSL::PKey::EC, context.key
          assert_fails { TLS.context(roots: files[:ca], certificate: files[:client], key: files[:ca]) }
          assert_fails { TLS.context(roots: files[:ca], certificate: files[:client]) }
        end
      end

      # Verifies: [CLIENT Connecting] the platform's authorities those of
      # SSL_CERT_FILE or SSL_CERT_DIR where set, and one there at least,
      # else refused.
      def test_platform_authorities
        Dir.mktmpdir do |dir|
          files = LiveServer::Certificates.write(dir)
          empty = File.join(dir, "empty")
          Dir.mkdir(empty)
          refused = with_environment(OpenSSL::X509::DEFAULT_CERT_DIR_ENV => empty) { assert_fails { TLS.context(platform: true) } }

          assert_match(/platform's certificate authorities/, refused.message)
          with_environment(OpenSSL::X509::DEFAULT_CERT_FILE_ENV => files[:ca]) { TLS.context(platform: true) }
        end
      end

      # Runs the block with +pairs+ in ENV, put back after.
      def with_environment(pairs)
        before = ENV.slice(*pairs.keys)
        pairs.each_key { |name| ENV.delete(name) }
        ENV.update(pairs)
        yield
      ensure
        pairs.each_key { |name| ENV.delete(name) }
        ENV.update(before)
      end

      # Verifies: [CLIENT Versions and key exchange] TLS 1.3 alone unless
      # told 1.2, and the groups offered as tls_key_exchange names them, in
      # any case, in order, X25519MLKEM768 first by default; a list of no
      # group, of a name no group has, or of one twice refused (08001).
      def test_versions_and_key_exchange
        told = Struct.new(:min_version, :ecdh_curves)
        [[:tls13, OpenSSL::SSL::TLS1_3_VERSION], [:tls12, OpenSSL::SSL::TLS1_2_VERSION]].each do |least, version|
          context = told.new
          TLS.offering(context, least, TLS::GROUPS + %w[NO_SUCH_GROUP])

          assert_equal version, context.min_version
          assert_equal("X25519", context.ecdh_curves.split(":").find { _1 == "X25519" })
        end
        assert_equal([TLS::GROUPS, %w[MLKEM1024 SECP384R1]], [nil, "mlkem1024, SECP384r1"].map { TLS.groups_of(_1) })
        ["", "X448", "X25519,x25519", "X25519,"].each { |wrong| assert_fails([-919, "08001"]) { TLS.groups_of(wrong) } }
        assert TLS.group_available?("X25519")
        refute TLS.group_available?("NO_SUCH_GROUP")
        missing = assert_fails { TLS.offering(OpenSSL::SSL::SSLContext.new, :tls13, %w[NO_SUCH_GROUP]) }

        assert_match(/no key exchange group/, missing.message)
      end

      # Verifies: [CLIENT A certificate held in memory] an identity of PEM
      # or of DER, its chain the client's own first, presented in place of
      # files, the key never shown; a chain of no certificate, a certificate
      # not of X.509, a key that cannot be read, one not the certificate's,
      # or a certificate expired, refused (08001) before any connection.
      def test_an_identity_held_in_memory
        Dir.mktmpdir do |dir|
          files = LiveServer::Certificates.write(dir)
          chain = File.read(files[:client])
          key = File.read(files[:client_key])
          pem = Identity.from_pem(chain, key)
          der = Identity.from_der([OpenSSL::X509::Certificate.new(chain).to_der], OpenSSL::PKey.read(key).private_to_der)
          context = TLS.context(roots: files[:ca], identity: der)

          assert_equal ["CN=ANN", "/CN=ANN"],
                       [context.cert.subject.to_s(OpenSSL::X509::Name::RFC2253), pem.inspect[%r{/CN=\w+}]]
          refute_includes pem.inspect, "PRIVATE"
          other = OpenSSL::PKey::EC.generate("prime256v1").to_pem

          [["", key], [chain, "x"], [chain, other]].each do |c, k|
            assert_fails([-919, "08001"]) do
              Identity.from_pem(c, k)
            end
          end
          assert_fails([-919, "08001"]) { Identity.from_der(["not a certificate"], key) }
          assert_fails([-919, "08001"]) { Identity.from_pem(chain, "not a key") }
          old_key = OpenSSL::PKey::EC.generate("prime256v1")
          old = LiveServer::Certificates.certificate("CN=ANN", old_key, [nil, old_key]).tap do |made|
            made.not_after = Time.at(978_307_200)
            made.sign(old_key, "SHA256")
          end
          expired = assert_fails([-919, "08001"]) { Identity.from_pem(old.to_pem, old_key.to_pem) }

          assert_equal "the client certificate of CN=ANN expired at 2001-01-01 00:00:00 UTC", expired.message
        end
      end

      # Verifies: [CLIENT TLS by mode] a refusal of the default verify-full
      # says why and what to do: no authority trusted, name one by
      # tls_roots, trust the platform's, or a weaker mode knowingly; a
      # certificate that does not verify, trust its authority or a weaker
      # mode; a server offering no TLS, plain TCP by a mode chosen
      # knowingly; another failure, no advice.
      def test_the_default_refusal_says_what_to_do
        files = TlsFiles.new(roots: nil, system_roots: false, certificate: nil, key: nil, server_name: nil,
                             least_version: :tls13, key_exchange: TLS::GROUPS, identity: nil)
        none = assert_fails { TLS.of_mode(:verify_full, files) }

        assert_match(/tls_mode verify-full verifies .*by tls_roots, .*tls_system_roots, .*weaker tls_mode knowingly/,
                     none.message)
        assert_equal([TLS::CERTIFICATE_ADVICE, TLS::NO_TLS_ADVICE, TLS::NO_TLS_ADVICE, ""],
                     [OpenSSL::SSL::SSLError.new("certificate verify failed"), EOFError.new,
                      OpenSSL::SSL::SSLError.new("wrong version number"), OpenSSL::SSL::SSLError.new("no shared group")]
                       .map { TLS.advice(_1) })
      end
    end
  end
end
