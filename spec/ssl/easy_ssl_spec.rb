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
end
