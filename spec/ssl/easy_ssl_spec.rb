# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'mkit/utils'
require 'mkit/ssl/easy_ssl'

describe MKIt::EasySSL do
  SMALL_KEY = OpenSSL::PKey::RSA.new(1024) # a key of 4096 takes seconds to make

  let(:dir) { Dir.mktmpdir }

  before { OpenSSL::PKey::RSA.stubs(:new).with(4096).returns(SMALL_KEY) }

  def path(file)
    "#{dir}/#{file}"
  end

  def mode(file)
    File.stat(path(file)).mode & 0o777
  end

  it 'creates the certificate, the key and the pem of HAProxy' do
    described_class.create_self_certificate(dir)

    [MKIt::Utils::MKIT_CRT, MKIt::Utils::MKIT_KEY, MKIt::Utils::MKIT_PEM].each { |file| assert File.size?(path(file)) }
    assert_includes File.read(path(MKIt::Utils::MKIT_PEM)), 'PRIVATE KEY'
  end

  it 'keeps the private key to its owner: the key, and the pem that holds it, are 600' do
    described_class.create_self_certificate(dir)

    assert_equal 0o600, mode(MKIt::Utils::MKIT_KEY)
    assert_equal 0o600, mode(MKIt::Utils::MKIT_PEM)
  end

  it 'leaves the certificate, which is public, readable' do
    described_class.create_self_certificate(dir)

    assert_equal 0o444, mode(MKIt::Utils::MKIT_CRT) & 0o444
  end

  it 'does not touch what is already there' do
    File.write(path(MKIt::Utils::MKIT_CRT), 'mine')

    described_class.create_self_certificate(dir)

    assert_equal 'mine', File.read(path(MKIt::Utils::MKIT_CRT))
    refute File.exist?(path(MKIt::Utils::MKIT_KEY))
  end

  describe 'the names of the certificate' do
    def cert(names)
      described_class.create_self_certificate(dir, names: names)
      OpenSSL::X509::Certificate.new(File.read(path(MKIt::Utils::MKIT_CRT)))
    end

    def alt_names(certificate)
      certificate.extensions.find { |e| e.oid == 'subjectAltName' }&.value
    end

    it 'puts the addresses as IP and the names as DNS in the subjectAltName' do
      assert_equal 'IP Address:10.210.198.1, DNS:mkit.example.com, IP Address:127.0.0.1',
                   alt_names(cert(['10.210.198.1', 'mkit.example.com', '127.0.0.1']))
    end

    it 'has no subjectAltName when it is given no name' do
      assert_nil alt_names(cert([]))
    end

    it 'is fit to be trusted by whoever connects: a server certificate that is its own authority' do
      certificate = cert(['10.210.198.1'])
      store = OpenSSL::X509::Store.new.tap { |s| s.add_cert(certificate) }

      assert store.verify(certificate)
      assert certificate.check_private_key(SMALL_KEY)
      assert_includes certificate.extensions.map(&:oid), 'extendedKeyUsage'
    end

    it 'checks the address it is reached by, and refuses another' do
      certificate = cert(['10.210.198.1', 'mkit.example.com'])

      assert OpenSSL::SSL.verify_certificate_identity(certificate, '10.210.198.1')
      assert OpenSSL::SSL.verify_certificate_identity(certificate, 'mkit.example.com')
      refute OpenSSL::SSL.verify_certificate_identity(certificate, '10.0.0.9')
    end

    it 'has a serial of its own and starts a day before now, for hosts whose clock is a little behind' do
      one = cert([])
      File.delete(path(MKIt::Utils::MKIT_CRT))
      two = cert([])

      refute_equal one.serial, two.serial
      assert_operator one.serial.to_i, :>, 0
      assert_operator one.not_before, :<, Time.now
    end
  end

  describe '.names' do
    it 'has the address of the network, localhost, the host name and the ones of the configuration, without repeating' do
      config = { 'my_network' => { 'ip' => '10.210.198.1' }, 'tls' => { 'names' => ['mkit.example.com', ' 10.210.198.1 ', ''] } }

      assert_equal ['10.210.198.1', 'localhost', '127.0.0.1', 'host-1', 'mkit.example.com'],
                   described_class.names(config, hostname: 'host-1')
    end

    it 'still has localhost when there is no configuration' do
      assert_equal %w[localhost 127.0.0.1 host-1], described_class.names(nil, hostname: 'host-1')
    end
  end

  describe 'how long the certificate is valid' do
    let(:day) { 24 * 60 * 60 }

    def days_left
      cert = OpenSSL::X509::Certificate.new(File.read(path(MKIt::Utils::MKIT_CRT)))
      ((cert.not_after - Time.now) / day).round
    end

    it 'is 10 years (3650 days) unless the configuration says otherwise' do
      described_class.create_self_certificate(dir)

      assert_equal 3650, days_left
    end

    it 'is the number of days it is asked for' do
      described_class.create_self_certificate(dir, validity_days: 90)

      assert_equal 90, days_left
    end

    it 'is read from tls.validity_days of the configuration' do
      assert_equal 365, described_class.validity_days('tls' => { 'validity_days' => 365 })
    end

    it 'is 3650 days when the configuration does not say, or has no tls' do
      assert_equal 3650, described_class.validity_days('tls' => { 'names' => ['a'] })
      assert_equal 3650, described_class.validity_days({})
      assert_equal 3650, described_class.validity_days(nil)
    end

    [0, -5, 1.5, '3650', true].each do |value|
      it "refuses #{value.inspect}: it must be a whole number of days, 1 or more" do
        error = assert_raises(MKIt::InvalidConfigurationException) do
          described_class.validity_days('tls' => { 'validity_days' => value })
        end

        assert_match(/tls\.validity_days must be an integer >= 1, not #{Regexp.escape(value.inspect)}/, error.message)
      end
    end
  end

  describe '.problems' do
    NOW_SSL = Time.utc(2026, 12, 7, 12)

    def write_cert(not_after:, names: ['10.210.198.1'])
      key = SMALL_KEY
      name = OpenSSL::X509::Name.parse('/CN=old')
      certificate = OpenSSL::X509::Certificate.new
      certificate.version = 2
      certificate.serial = 1
      certificate.not_before = not_after - (70 * 24 * 60 * 60)
      certificate.not_after = not_after
      certificate.public_key = key.public_key
      certificate.subject = certificate.issuer = name
      unless names.empty?
        factory = OpenSSL::X509::ExtensionFactory.new(certificate, certificate)
        certificate.add_extension(factory.create_extension('subjectAltName', names.map { |n| "IP:#{n}" }.join(',')))
      end
      certificate.sign(key, OpenSSL::Digest.new('SHA256'))
      File.write(path(MKIt::Utils::MKIT_CRT), certificate.to_pem)
    end

    it 'says nothing when there is no certificate yet' do
      assert_empty described_class.problems(dir, now: NOW_SSL)
    end

    it 'says nothing of a certificate that is valid and has its names' do
      write_cert(not_after: NOW_SSL + (200 * 24 * 60 * 60))

      assert_empty described_class.problems(dir, now: NOW_SSL)
    end

    it 'says when it has expired' do
      write_cert(not_after: Time.utc(2024, 5, 3))

      assert_equal ['expired on 2024-05-03'], described_class.problems(dir, now: NOW_SSL)
    end

    it 'says when it is about to' do
      write_cert(not_after: NOW_SSL + (10 * 24 * 60 * 60))

      assert_equal ['expires on 2026-12-17'], described_class.problems(dir, now: NOW_SSL)
    end

    it 'says when it has no subjectAltName, the one an older mkit made' do
      write_cert(not_after: NOW_SSL + (200 * 24 * 60 * 60), names: [])

      assert_match(/no subjectAltName/, described_class.problems(dir, now: NOW_SSL).first)
    end

    it 'says when it cannot be read' do
      File.write(path(MKIt::Utils::MKIT_CRT), 'not a certificate')

      assert_match(/cannot be read/, described_class.problems(dir, now: NOW_SSL).first)
    end

    it 'warns with what to do, and does not replace it' do
      write_cert(not_after: Time.utc(2024, 5, 3), names: [])
      before = File.read(path(MKIt::Utils::MKIT_CRT))
      logger = mock('logger')
      logger.expects(:warn).twice.with(regexp_matches(/remove mkit\.crt, mkit\.key and mkit\.pem and restart/))

      described_class.warn_about(dir, logger, now: NOW_SSL)

      assert_equal before, File.read(path(MKIt::Utils::MKIT_CRT))
    end
  end
end
