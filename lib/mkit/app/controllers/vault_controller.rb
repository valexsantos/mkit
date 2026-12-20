# frozen_string_literal: true

require 'mkit/app/mkit_server'
require 'mkit/vault/client'
require 'mkit/vault/reference'
require 'mkit/vault/settings'

# `mkit vault`: the secrets of a vault, by the same reference a service uses (vault://name/mount/path#key). MKIt does
# not decide what is allowed: the policy of the token of the vault does, and a refusal is told as it is. The value of
# `set` comes in the body, never in the address, so no log of requests has it.
class VaultController < MKIt::Server
  # writes the value (the body) in the key of the reference
  put '/mkit/vault/secret' do
    reference = vault_reference
    vault_client(reference).write(reference, request.body.read.to_s)
    "ok\n"
  rescue MKIt::Vault::Error => e
    vault_failed(e)
  end

  # the keys of the secret, one per line; with `show` their values (KEY=value), or only the value of the key asked for
  get '/mkit/vault/secret' do
    reference = vault_reference(require_key: false)
    client = vault_client(reference)
    next vault_secret(client, reference) if params[:show].to_s == 'true'

    "#{client.keys(reference).join("\n")}\n"
  rescue MKIt::Vault::Error => e
    vault_failed(e)
  end

  # removes a key, or the whole secret when the reference has no key
  delete '/mkit/vault/secret' do
    reference = vault_reference(require_key: false)
    client = vault_client(reference)
    reference.key.nil? ? client.delete_secret(reference) : client.delete_key(reference)
    "ok\n"
  rescue MKIt::Vault::Error => e
    vault_failed(e)
  end

  # what is under a path
  get '/mkit/vault/list' do
    reference = vault_reference(require_key: false, folder: true)
    "#{vault_client(reference).list(reference).join("\n")}\n"
  rescue MKIt::Vault::Error => e
    vault_failed(e)
  end

  # is the vault there and the token valid (and, with a reference, what the token can do on it)
  get '/mkit/vault/test/:name' do
    reference = params[:ref].to_s.empty? ? nil : vault_reference(require_key: false)
    result = MKIt::Vault::Client.new(MKIt::Vault::Settings.for(params[:name])).test(reference)
    vault_test_text(params[:name], result)
  rescue MKIt::Vault::Error => e
    vault_failed(e)
  end

  helpers do
    def vault_reference(require_key: true, folder: false)
      MKIt::Vault::Reference.parse(params[:ref].to_s, require_key: require_key, folder: folder)
    rescue MKIt::Vault::Error => e
      halt 400, "#{e.message}\n"
    end

    def vault_client(reference)
      MKIt::Vault::Client.new(MKIt::Vault::Settings.for(reference.name))
    end

    # the value of the key of the reference, or every KEY=value of the secret
    def vault_secret(client, reference)
      keys = client.read(reference)
      return "#{keys[reference.key]}\n" if reference.key && keys.key?(reference.key)
      raise MKIt::Vault::Error, "vault '#{reference.name}': #{reference.location} has no key '#{reference.key}'" if reference.key

      "#{keys.map { |key, value| "#{key}=#{value}" }.join("\n")}\n"
    end

    def vault_test_text(name, result)
      lines = ["vault '#{name}': ok (#{result['address']})", "policies: #{Array(result['policies']).join(', ')}"]
      lines << "capabilities: #{Array(result['capabilities']).join(', ')}" if result.key?('capabilities')
      "#{lines.join("\n")}\n"
    end

    # the refusal of the vault stays a 403; what is not there a 404; the rest is a vault that does not answer well
    def vault_failed(error)
      code = case error
             when MKIt::Vault::NotFound then 404
             else error.status == 403 ? 403 : 502
             end
      halt code, "#{error.message}\n"
    end
  end
end
