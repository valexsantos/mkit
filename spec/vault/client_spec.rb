# frozen_string_literal: true

require 'spec_helper'
require 'mkit/vault/client'
require 'mkit/vault/reference'
require 'mkit/vault/settings'

describe MKIt::Vault::Client do
  def settings(address, **over)
    MKIt::Vault::Settings.new('mkit', { 'address' => address, 'token' => 's.tok' }.merge(over))
  end

  def ref(text = 'vault://mkit/secret/db/api#PASS', **options)
    MKIt::Vault::Reference.parse(text, **options)
  end

  let(:v2_secret) { { 'data' => { 'data' => { 'PASS' => 'p4ss', 'USER' => 'app' }, 'metadata' => { 'version' => 3 } } } }

  describe 'reading (KV v2)' do
    it 'asks /v1/<mount>/data/<path> with the token and returns the keys of the secret' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, requests|
        keys = described_class.new(settings(address)).read(ref)

        assert_equal({ 'PASS' => 'p4ss', 'USER' => 'app' }, keys)
        assert_equal 's.tok', requests.first[:headers]['x-vault-token']
      end
    end

    it 'gives the value of the key of the reference' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        assert_equal 'p4ss', described_class.new(settings(address)).value(ref)
      end
    end

    it 'says the key that is missing, with the place and no value' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).value(ref('vault://mkit/secret/db/api#NOPE')) }

        assert_equal "vault 'mkit': secret/db/api has no key 'NOPE'", error.message
      end
    end
  end

  describe 'reading (KV v1)' do
    it 'asks /v1/<mount>/<path> and reads data' do
      with_fake_vault({ ['GET', '/v1/secret/db/api'] => [200, { 'data' => { 'PASS' => 'old' } }] }) do |address, _|
        assert_equal 'old', described_class.new(settings(address, 'kv_version' => 1)).value(ref)
      end
    end
  end

  describe 'what goes wrong' do
    it 'says it when the secret is not there' do
      with_fake_vault({}) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': there is no secret at secret/db/api (404)", error.message
      end
    end

    it 'says it when the token cannot read it, and never the token' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [403, { 'errors' => ['permission denied'] }] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': the token cannot read secret/db/api (403)", error.message
        refute_includes error.message, 's.tok'
      end
    end

    it 'says the status and what the vault said for the others' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [503, { 'errors' => ['Vault is sealed'] }] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': secret/db/api answered 503: Vault is sealed", error.message
      end
    end

    it 'says it when the vault cannot be reached' do
      error = assert_raises(MKIt::Vault::Error) { described_class.new(settings('http://127.0.0.1:1')).read(ref) }

      assert_match(%r{\Avault 'mkit' is not reachable at http://127.0.0.1:1: }, error.message)
    end

    it 'does not put a value of the answer in an error of another kind' do
      body = { 'data' => { 'data' => 'not a map' } }
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, body] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).read(ref) }

        assert_equal "vault 'mkit': secret/db/api has an answer mkit does not understand", error.message
      end
    end
  end
end

describe MKIt::Vault::Client do
  def settings(address, **over)
    MKIt::Vault::Settings.new('mkit', { 'address' => address, 'token' => 's.tok' }.merge(over))
  end

  def ref(text = 'vault://mkit/secret/db/api#PASS', **options)
    MKIt::Vault::Reference.parse(text, **options)
  end

  let(:v2_secret) { { 'data' => { 'data' => { 'PASS' => 'p4ss', 'USER' => 'app' } } } }

  describe 'writing' do
    it 'keeps the other keys of the secret (KV v2: reads, merges, writes under data)' do
      routes = { ['GET', '/v1/secret/data/db/api'] => [200, v2_secret], ['POST', '/v1/secret/data/db/api'] => [200, {}] }
      with_fake_vault(routes) do |address, requests|
        described_class.new(settings(address)).write(ref, 'n3w')

        sent = JSON.parse(requests.last[:body])

        assert_equal({ 'data' => { 'PASS' => 'n3w', 'USER' => 'app' } }, sent)
        assert_equal 's.tok', requests.last[:headers]['x-vault-token']
      end
    end

    it 'creates the secret when there is none' do
      with_fake_vault({ ['POST', '/v1/secret/data/db/api'] => [200, {}] }) do |address, requests|
        described_class.new(settings(address)).write(ref, 'first')

        assert_equal({ 'data' => { 'PASS' => 'first' } }, JSON.parse(requests.last[:body]))
      end
    end

    it 'writes the keys at the top level in KV v1' do
      routes = { ['GET', '/v1/secret/db/api'] => [200, { 'data' => { 'USER' => 'app' } }], ['POST', '/v1/secret/db/api'] => [204, ''] }
      with_fake_vault(routes) do |address, requests|
        described_class.new(settings(address, 'kv_version' => 1)).write(ref, 'x')

        assert_equal({ 'USER' => 'app', 'PASS' => 'x' }, JSON.parse(requests.last[:body]))
      end
    end

    it 'says the token cannot write, with the place' do
      routes = { ['GET', '/v1/secret/data/db/api'] => [200, v2_secret], ['POST', '/v1/secret/data/db/api'] => [403, { 'errors' => ['denied'] }] }
      with_fake_vault(routes) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).write(ref, 'x') }

        assert_equal "vault 'mkit': the token cannot write secret/db/api (403)", error.message
      end
    end

    it 'does not write a secret it cannot read to merge with: a 403 on the read is told as such' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [403, {}] }) do |address, requests|
        assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).write(ref, 'x') }
        assert_equal 1, requests.size
      end
    end
  end

  describe 'removing' do
    it 'removes one key and writes the rest' do
      routes = { ['GET', '/v1/secret/data/db/api'] => [200, v2_secret], ['POST', '/v1/secret/data/db/api'] => [200, {}] }
      with_fake_vault(routes) do |address, requests|
        described_class.new(settings(address)).delete_key(ref)

        assert_equal({ 'data' => { 'USER' => 'app' } }, JSON.parse(requests.last[:body]))
      end
    end

    it 'removes the secret (all its versions) when the last key goes' do
      secret = { 'data' => { 'data' => { 'PASS' => 'p4ss' } } }
      routes = { ['GET', '/v1/secret/data/db/api'] => [200, secret], ['DELETE', '/v1/secret/metadata/db/api'] => [204, ''] }
      with_fake_vault(routes) do |address, requests|
        described_class.new(settings(address)).delete_key(ref)

        assert_equal 'DELETE', requests.last[:verb]
      end
    end

    it 'says the key that is not there' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).delete_key(ref('vault://mkit/secret/db/api#NOPE')) }

        assert_equal "vault 'mkit': secret/db/api has no key 'NOPE'", error.message
      end
    end

    it 'removes a whole secret' do
      with_fake_vault({ ['DELETE', '/v1/secret/metadata/db/api'] => [204, ''] }) do |address, requests|
        described_class.new(settings(address)).delete_secret(ref('vault://mkit/secret/db/api', require_key: false))

        assert_equal ['DELETE', '/v1/secret/metadata/db/api'], requests.last.values_at(:verb, :target)
      end
    end

    it 'removes a whole secret in KV v1 at /v1/<mount>/<path>' do
      with_fake_vault({ ['DELETE', '/v1/secret/db/api'] => [204, ''] }) do |address, requests|
        described_class.new(settings(address, 'kv_version' => 1)).delete_secret(ref('vault://mkit/secret/db/api', require_key: false))

        assert_equal '/v1/secret/db/api', requests.last[:target]
      end
    end
  end

  describe 'listing' do
    it 'lists what is under a path (KV v2: metadata with list=true)' do
      body = { 'data' => { 'keys' => ['api', 'web', 'old/'] } }
      with_fake_vault({ ['GET', '/v1/secret/metadata/db'] => [200, body] }) do |address, requests|
        keys = described_class.new(settings(address)).list(ref('vault://mkit/secret/db', require_key: false))

        assert_equal ['api', 'web', 'old/'], keys
        assert_equal '/v1/secret/metadata/db?list=true', requests.last[:target]
      end
    end

    it 'lists the root of a mount' do
      body = { 'data' => { 'keys' => ['db/', 'api'] } }
      with_fake_vault({ ['GET', '/v1/secret/metadata/'] => [200, body] }) do |address, requests|
        keys = described_class.new(settings(address)).list(ref('vault://mkit/secret', require_key: false, folder: true))

        assert_equal ['db/', 'api'], keys
        assert_equal '/v1/secret/metadata/?list=true', requests.last[:target]
      end
    end

    it 'lists the root of a mount (KV v1)' do
      with_fake_vault({ ['GET', '/v1/secret/'] => [200, { 'data' => { 'keys' => ['db'] } }] }) do |address, requests|
        keys = described_class.new(settings(address, 'kv_version' => 1)).list(ref('vault://mkit/secret/', require_key: false, folder: true))

        assert_equal ['db'], keys
        assert_equal '/v1/secret/?list=true', requests.last[:target]
      end
    end

    it 'has no keys for a path with nothing under it' do
      with_fake_vault({}) do |address, _|
        assert_equal [], described_class.new(settings(address)).list(ref('vault://mkit/secret/db', require_key: false))
      end
    end

    it 'says the names of the keys of a secret, with no value' do
      with_fake_vault({ ['GET', '/v1/secret/data/db/api'] => [200, v2_secret] }) do |address, _|
        assert_equal %w[PASS USER], described_class.new(settings(address)).keys(ref('vault://mkit/secret/db/api', require_key: false))
      end
    end
  end

  describe 'testing' do
    it 'says the token is valid' do
      with_fake_vault({ ['GET', '/v1/auth/token/lookup-self'] => [200, { 'data' => { 'policies' => %w[default mkit] } }] }) do |address, _|
        assert_equal({ 'address' => address, 'policies' => %w[default mkit] }, described_class.new(settings(address)).test)
      end
    end

    it 'says what the token can do on a secret' do
      routes = { ['GET', '/v1/auth/token/lookup-self'] => [200, { 'data' => { 'policies' => ['mkit'] } }],
                 ['POST', '/v1/sys/capabilities-self'] => [200, { 'capabilities' => %w[read list] }] }
      with_fake_vault(routes) do |address, requests|
        result = described_class.new(settings(address)).test(ref('vault://mkit/secret/db/api', require_key: false))

        assert_equal %w[read list], result['capabilities']
        assert_equal({ 'paths' => ['secret/data/db/api'] }, JSON.parse(requests.last[:body]))
      end
    end

    it 'says the token is not valid' do
      with_fake_vault({ ['GET', '/v1/auth/token/lookup-self'] => [403, { 'errors' => ['permission denied'] }] }) do |address, _|
        error = assert_raises(MKIt::Vault::Error) { described_class.new(settings(address)).test }

        assert_equal "vault 'mkit': the token is not valid or cannot look itself up (403)", error.message
      end
    end
  end
end

describe MKIt::Vault::Client, 'with https and a certificate of its own' do
  def self_signed_server
    key = OpenSSL::PKey::RSA.new(2048)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse('/CN=127.0.0.1')
    cert.public_key = key.public_key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    cert.sign(key, OpenSSL::Digest.new('SHA256'))
    context = OpenSSL::SSL::SSLContext.new
    context.cert = cert
    context.key = key
    OpenSSL::SSL::SSLServer.new(TCPServer.new('127.0.0.1', 0), context)
  end

  def serving
    server = self_signed_server
    thread = Thread.new do
      loop do
        client = server.accept
        client.gets
        nil while (line = client.gets) && line != "\r\n"
        body = '{"data":{"data":{"PASS":"p4ss"}}}'
        client.write "HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}"
        client.close
      rescue OpenSSL::SSL::SSLError, IOError, SystemCallError
        next
      end
    end
    yield "https://127.0.0.1:#{server.to_io.addr[1]}"
  ensure
    thread&.kill
    server&.close
  end

  def vault(address, **over)
    described_class.new(MKIt::Vault::Settings.new('mkit', { 'address' => address, 'token' => 't' }.merge(over)))
  end

  let(:reference) { MKIt::Vault::Reference.parse('vault://mkit/secret/db#PASS') }

  it 'refuses a certificate that is not trusted, by default' do
    serving do |address|
      error = assert_raises(MKIt::Vault::Error) { vault(address).value(reference) }
      assert_match(/not reachable/, error.message)
    end
  end

  it 'reads from it with insecure: true' do
    serving { |address| assert_equal 'p4ss', vault(address, 'insecure' => true).value(reference) }
  end
end
