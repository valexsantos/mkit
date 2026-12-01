require 'openssl'

module MKIt
  class EasySSL
    def self.create_self_certificate(cert_dir)
      unless File.exist?("#{cert_dir}/#{MKIt::Utils::MKIT_CRT}")
        key = OpenSSL::PKey::RSA.new 4096
        name = OpenSSL::X509::Name.parse '/CN=MKIt/DC=server'
        cert = OpenSSL::X509::Certificate.new
        cert.version = 2
        cert.serial = 0
        cert.not_before = Time.now
        cert.not_after = Time.now + 20 * 365 * 24 * 60 * 60
        cert.public_key = key.public_key
        cert.subject = name
        cert.issuer = name
        cert.sign key, OpenSSL::Digest.new('SHA256')
        # my cert and key files: the key, and the pem that has it too, are for their owner only
        write "#{cert_dir}/#{MKIt::Utils::MKIT_CRT}", cert.to_pem, 0o644
        write "#{cert_dir}/#{MKIt::Utils::MKIT_KEY}", key.to_pem, 0o600
        # haproxy default ssl cert
        write "#{cert_dir}/#{MKIt::Utils::MKIT_PEM}", cert.to_pem + key.to_pem, 0o600
      end
    end

    # `mode` is the one the file is created with: it is never readable by others, not even for a moment
    def self.write(path, content, mode)
      File.open(path, 'w', mode) { |io| io.write content }
    end
    private_class_method :write
  end
end

