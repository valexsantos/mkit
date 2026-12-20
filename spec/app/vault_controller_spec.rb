# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'rack/test'
require 'sinatra/base'
require 'cgi'
require 'yaml'
require 'tempfile'
require 'mkit/config/config'
require 'mkit/app/mkit_server'
require 'mkit/app/controllers/vault_controller'

describe VaultController do
  include Rack::Test::Methods

  KEY = 'test-key' unless defined?(KEY)

  def app
    VaultController
  end

  def self.config_file
    @config_file ||= Tempfile.new(['mkit', '.yml']).tap do |f|
      f.write({ 'mkit' => { 'clients' => [{ 'id' => KEY }] } }.to_yaml)
      f.flush
    end
  end

  let(:client) { mock('vault client') }
  let(:ref) { 'vault://mkit/secret/db/api#PASS' }

  before do
    MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
    header 'X-API-KEY', KEY
    MKIt::Vault::Settings.stubs(:for).with('mkit').returns(stub('settings'))
    MKIt::Vault::Client.stubs(:new).returns(client)
  end

  it 'asks for the key of the client like the other routes' do
    header 'X-API-KEY', 'nope'
    get '/mkit/vault/list', ref: 'vault://mkit/secret/db'

    assert_equal 401, last_response.status
  end

  describe 'PUT /mkit/vault/secret' do
    it 'writes the body, not an address parameter, in the key of the reference' do
      client.expects(:write).with { |reference, value| reference.to_s == ref && value == 's3cret' }
      put "/mkit/vault/secret?ref=#{CGI.escape(ref)}", 's3cret', 'CONTENT_TYPE' => 'text/plain'

      assert_equal 200, last_response.status
      assert_equal "ok\n", last_response.body
      refute_includes last_request.url, 's3cret'
      assert_includes last_request.url, '%23PASS'
    end

    it 'refuses a reference without a key (400), writing nothing' do
      client.expects(:write).never
      put "/mkit/vault/secret?ref=#{CGI.escape('vault://mkit/secret/db')}", 'x', 'CONTENT_TYPE' => 'text/plain'

      assert_equal 400, last_response.status
      assert_match(/has no key/, last_response.body)
    end

    it 'tells a refusal of the vault as a 403, with the message of the client' do
      client.stubs(:write).raises(MKIt::Vault::Error.new("vault 'mkit': the token cannot write secret/db/api (403)", status: 403))
      put "/mkit/vault/secret?ref=#{CGI.escape(ref)}", 'x', 'CONTENT_TYPE' => 'text/plain'

      assert_equal 403, last_response.status
      assert_equal "vault 'mkit': the token cannot write secret/db/api (403)\n", last_response.body
    end

    it 'says a vault that does not answer well as a 502, and one that is not configured too' do
      client.stubs(:write).raises(MKIt::Vault::Error, "vault 'mkit' is not reachable at http://v: refused")
      put "/mkit/vault/secret?ref=#{CGI.escape(ref)}", 'x', 'CONTENT_TYPE' => 'text/plain'

      assert_equal 502, last_response.status
    end
  end

  describe 'GET /mkit/vault/secret' do
    it 'says the keys and never the values' do
      client.stubs(:keys).returns(%w[PASS USER])
      get '/mkit/vault/secret', ref: 'vault://mkit/secret/db/api'

      assert_equal "PASS\nUSER\n", last_response.body
    end

    it 'says the value of the key of the reference with show=true' do
      client.stubs(:read).returns('PASS' => 'p4ss', 'USER' => 'app')
      get '/mkit/vault/secret', ref: ref, show: 'true'

      assert_equal "p4ss\n", last_response.body
    end

    it 'says every KEY=value of the secret with show=true and no key' do
      client.stubs(:read).returns('PASS' => 'p4ss', 'USER' => 'app')
      get '/mkit/vault/secret', ref: 'vault://mkit/secret/db/api', show: 'true'

      assert_equal "PASS=p4ss\nUSER=app\n", last_response.body
    end

    it 'says a key that is not there, as a 502 with the message and no value' do
      client.stubs(:read).returns('USER' => 'app')
      get '/mkit/vault/secret', ref: ref, show: 'true'

      assert_equal 502, last_response.status
      assert_equal "vault 'mkit': secret/db/api has no key 'PASS'\n", last_response.body
    end

    it 'says a secret that is not there as a 404' do
      client.stubs(:keys).raises(MKIt::Vault::NotFound.new("vault 'mkit': there is no secret at secret/db/api (404)", status: 404))
      get '/mkit/vault/secret', ref: 'vault://mkit/secret/db/api'

      assert_equal 404, last_response.status
    end
  end

  describe 'DELETE /mkit/vault/secret' do
    it 'removes a key when the reference has one' do
      client.expects(:delete_key).with { |reference| reference.to_s == ref }
      delete '/mkit/vault/secret', ref: ref

      assert_equal "ok\n", last_response.body
    end

    it 'removes the secret when it has none' do
      client.expects(:delete_secret).with { |reference| reference.to_s == 'vault://mkit/secret/db/api' }
      delete '/mkit/vault/secret', ref: 'vault://mkit/secret/db/api'

      assert_equal 200, last_response.status
    end
  end

  describe 'GET /mkit/vault/list' do
    it 'lists what is under the path, one per line' do
      client.stubs(:list).returns(['api', 'web', 'old/'])
      get '/mkit/vault/list', ref: 'vault://mkit/secret/db'

      assert_equal "api\nweb\nold/\n", last_response.body
    end

    it 'lists the mount alone' do
      client.expects(:list).with { |reference| reference.mount == 'secret' && reference.path.empty? }.returns(['db/'])
      get '/mkit/vault/list', ref: 'vault://mkit/secret'

      assert_equal "db/\n", last_response.body
    end
  end

  describe 'GET /mkit/vault/test/:name' do
    it 'says the vault answers and what the token can do' do
      client.stubs(:test).returns('address' => 'http://v:8200', 'policies' => %w[default mkit], 'capabilities' => %w[read list])
      get '/mkit/vault/test/mkit', ref: 'vault://mkit/secret/db'

      assert_equal "vault 'mkit': ok (http://v:8200)\npolicies: default, mkit\ncapabilities: read, list\n", last_response.body
    end

    it 'says it for a vault that is not configured, as a 502' do
      MKIt::Vault::Settings.stubs(:for).with('nope').raises(MKIt::Vault::Error, "vault 'nope' is not configured (mkit_config.yml has: mkit)")
      get '/mkit/vault/test/nope'

      assert_equal 502, last_response.status
      assert_match(/not configured/, last_response.body)
    end
  end
end
