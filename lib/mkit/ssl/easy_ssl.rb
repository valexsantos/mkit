# frozen_string_literal: true

require 'openssl'
require 'ipaddr'
require 'securerandom'
require 'socket'
require 'mkit/exceptions'

module MKIt
  # The certificate of the server (the API, the dashboard and, as mkit.pem, HAProxy's default one): a self-signed one,
  # made the first time the daemon runs. A client that verifies it (Prometheus, curl --cacert) needs the names it
  # connects to in its subjectAltName, and a certificate that has not expired.
  class EasySSL
    DEFAULT_VALIDITY_DAYS = 3650 # 10 years
    WARN_DAYS = 30
    DAY = 24 * 60 * 60

    # The names the certificate is for: the address of mkit's network, localhost, the host name and `tls.names` of the
    # configuration (an address or a name each: where the server is reached from outside).
    def self.names(mkit_config, hostname: Socket.gethostname)
      config = mkit_config || {}
      ([config.dig('my_network', 'ip'), 'localhost', '127.0.0.1', hostname] + Array(config.dig('tls', 'names')))
        .map { |name| name.to_s.strip }.reject(&:empty?).uniq
    end

    # How many days a new certificate is valid: `tls.validity_days` of the configuration, 10 years without it.
    # It only counts when the certificate is made: one that is already there keeps its own.
    def self.validity_days(mkit_config)
      days = (mkit_config || {}).dig('tls', 'validity_days')
      return DEFAULT_VALIDITY_DAYS if days.nil?
      return days if days.is_a?(Integer) && days >= 1

      raise InvalidConfigurationException,
            "MKIt :: Invalid Configuration :: tls.validity_days must be an integer >= 1, not #{days.inspect}"
    end

    # Makes the certificate, the key and the pem of HAProxy, unless the certificate is already there (it is never
    # replaced: others may trust it). names: what goes into its subjectAltName (see .names), validity_days: how long
    # it is valid (see .validity_days).
    def self.create_self_certificate(cert_dir, names: [], validity_days: DEFAULT_VALIDITY_DAYS)
      return if File.exist?("#{cert_dir}/#{MKIt::Utils::MKIT_CRT}")

      key = OpenSSL::PKey::RSA.new 4096
      cert = certificate_for(key, names, validity_days)
      # my cert and key files: the key, and the pem that has it too, are for their owner only
      write "#{cert_dir}/#{MKIt::Utils::MKIT_CRT}", cert.to_pem, 0o644
      write "#{cert_dir}/#{MKIt::Utils::MKIT_KEY}", key.to_pem, 0o600
      # haproxy default ssl cert
      write "#{cert_dir}/#{MKIt::Utils::MKIT_PEM}", cert.to_pem + key.to_pem, 0o600
    end

    # What is wrong with the certificate that is there, as texts ([] when nothing is): expired or about to be, without
    # subjectAltName (a client that verifies it refuses it), or not readable.
    def self.problems(cert_dir, now: Time.now)
      file = "#{cert_dir}/#{MKIt::Utils::MKIT_CRT}"
      return [] unless File.exist?(file)

      cert = OpenSSL::X509::Certificate.new(File.read(file))
      [validity_problem(cert, now), (names_problem unless subject_alt_name?(cert))].compact
    rescue OpenSSL::X509::CertificateError => e
      ["cannot be read (#{e.message})"]
    end

    # Says each of them, once, and what to do. It does not replace the certificate: that is for who owns it.
    def self.warn_about(cert_dir, logger, now: Time.now)
      problems(cert_dir, now: now).each do |problem|
        logger.warn("the certificate #{cert_dir}/#{MKIt::Utils::MKIT_CRT} #{problem}. To make a new one, remove " \
                    "#{MKIt::Utils::MKIT_CRT}, #{MKIt::Utils::MKIT_KEY} and #{MKIt::Utils::MKIT_PEM} and restart " \
                    '(clients that trust this one have to trust the new one)')
      end
    end

    # `mode` is the one the file is created with: it is never readable by others, not even for a moment
    def self.write(path, content, mode)
      File.open(path, 'w', mode) { |io| io.write content }
    end

    def self.certificate_for(key, names, validity_days)
      name = OpenSSL::X509::Name.parse '/CN=MKIt/DC=server'
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = SecureRandom.random_number(2**63) + 1
      cert.not_before = Time.now - DAY
      cert.not_after = Time.now + (validity_days * DAY)
      cert.public_key = key.public_key
      cert.subject = name
      cert.issuer = name
      add_extensions(cert, names)
      cert.sign key, OpenSSL::Digest.new('SHA256')
      cert
    end

    # It is its own authority: a client that trusts this file (ca_file) must find it fit to be one.
    def self.add_extensions(cert, names)
      factory = OpenSSL::X509::ExtensionFactory.new(cert, cert)
      list = [['basicConstraints', 'CA:TRUE', true],
              ['keyUsage', 'digitalSignature,keyEncipherment,keyCertSign', true],
              ['extendedKeyUsage', 'serverAuth', false],
              ['subjectKeyIdentifier', 'hash', false]]
      list << ['subjectAltName', names.map { |n| alt_name(n) }.join(','), false] unless names.empty?
      list.each { |oid, value, critical| cert.add_extension(factory.create_extension(oid, value, critical)) }
    end

    def self.alt_name(name)
      IPAddr.new(name)
      "IP:#{name}"
    rescue IPAddr::Error
      "DNS:#{name}"
    end

    def self.subject_alt_name?(cert)
      cert.extensions.any? { |extension| extension.oid == 'subjectAltName' }
    end

    def self.validity_problem(cert, now)
      day = cert.not_after.utc.strftime('%Y-%m-%d')
      return "expired on #{day}" if cert.not_after < now

      "expires on #{day}" if cert.not_after < now + (WARN_DAYS * DAY)
    end

    def self.names_problem
      'has no subjectAltName: a client that verifies it (Prometheus, curl) refuses it'
    end

    private_class_method :write, :certificate_for, :add_extensions, :alt_name, :subject_alt_name?, :validity_problem,
                         :names_problem
  end
end
