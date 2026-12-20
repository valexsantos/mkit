# frozen_string_literal: true

require 'spec_helper'
require 'mkit/config/env'
require 'mkit/workflow/definition'

describe MKIt::Config::Env do
  def resolve(environ, **options)
    described_class.new(environ, **options)
  end

  it 'reads a key at the root of mkit' do
    assert_equal({ 'name' => 'blue' }, resolve({ 'MKIT_NAME' => 'blue' }).to_h)
  end

  it 'cuts the underscores of a name against the known keys' do
    assert_equal({ 'my_network' => { 'ip' => '10.211.198.1' } }, resolve({ 'MKIT_MY_NETWORK_IP' => '10.211.198.1' }).to_h)
  end

  it 'reaches a key several levels down' do
    result = resolve({ 'MKIT_HAPROXY_CTRL_RELOAD' => 'svc -h x' }).to_h

    assert_equal({ 'haproxy' => { 'ctrl' => { 'reload' => 'svc -h x' } } }, result)
  end

  it 'reads a number as an integer' do
    assert_equal({ 'pod' => { 'termination_grace_seconds' => 9 } },
                 resolve({ 'MKIT_POD_TERMINATION_GRACE_SECONDS' => '9' }).to_h)
  end

  it 'reads true as a boolean and a flow list as a list' do
    result = resolve({ 'MKIT_TLS_NAMES' => '[a.example, b.example]' }).to_h

    assert_equal({ 'tls' => { 'names' => %w[a.example b.example] } }, result)
  end

  it 'leaves a value that is not a number as the string it is, so the validation of the code can refuse it' do
    assert_equal({ 'jobs' => { 'threads' => 'abc' } }, resolve({ 'MKIT_JOBS_THREADS' => 'abc' }).to_h)
  end

  it 'resolves the nested watchdog probes' do
    result = resolve({ 'MKIT_WATCHDOG_PROBES_FAILURE_THRESHOLD' => '4' }).to_h

    assert_equal({ 'watchdog' => { 'probes' => { 'failure_threshold' => 4 } } }, result)
  end

  it 'keeps a path as a string' do
    result = resolve({ 'MKIT_CONTAINER_SOCKET' => '/run/podman/podman.sock' }).to_h

    assert_equal({ 'container' => { 'socket' => '/run/podman/podman.sock' } }, result)
  end

  it 'keeps a text key a string even when it looks like a number or a boolean' do
    assert_equal({ 'name' => '123' }, resolve({ 'MKIT_NAME' => '123' }).to_h)
    assert_equal({ 'database' => { 'env' => 'yes' } }, resolve({ 'MKIT_DATABASE_ENV' => 'yes' }).to_h)
  end

  it 'keeps a value that YAML would read as a map as the string it is' do
    assert_equal({ 'haproxy' => { 'ctrl' => { 'bin' => 'a: b' } } }, resolve({ 'MKIT_HAPROXY_CTRL_BIN' => 'a: b' }).to_h)
  end

  describe 'the free map pod.environment' do
    it 'takes what follows as the name of the pod variable, as written' do
      result = resolve({ 'MKIT_POD_ENVIRONMENT_OTEL_EXPORTER_OTLP_ENDPOINT' => 'http://c:4317' }).to_h

      assert_equal({ 'pod' => { 'environment' => { 'OTEL_EXPORTER_OTLP_ENDPOINT' => 'http://c:4317' } } }, result)
    end

    it 'keeps the value a string' do
      result = resolve({ 'MKIT_POD_ENVIRONMENT_RETRIES' => '1' }).to_h

      assert_equal({ 'pod' => { 'environment' => { 'RETRIES' => '1' } } }, result)
    end

    it 'is not a value by itself' do
      env = resolve({ 'MKIT_POD_ENVIRONMENT' => 'x' })

      assert_equal({}, env.to_h)
      assert_match(/MKIT_POD_ENVIRONMENT/, env.warnings.first)
    end
  end

  describe 'the vaults' do
    it 'reads the fields of a vault, the name being what comes before the field (it may have a _)' do
      result = resolve({ 'MKIT_VAULT_MKIT_ADDRESS' => 'http://v:8200', 'MKIT_VAULT_MKIT_KV_VERSION' => '1',
                         'MKIT_VAULT_MY_VAULT_TOKEN_FILE' => '/run/t', 'MKIT_VAULT_MY_VAULT_TIMEOUT' => '9' }).to_h

      assert_equal({ 'vault' => { 'mkit' => { 'address' => 'http://v:8200', 'kv_version' => 1 },
                                  'my_vault' => { 'token_file' => '/run/t', 'timeout' => 9 } } }, result)
    end

    it 'reads insecure as a boolean' do
      result = resolve({ 'MKIT_VAULT_MKIT_INSECURE' => 'true' }).to_h

      assert_equal({ 'vault' => { 'mkit' => { 'insecure' => true } } }, result)
    end

    it 'keeps the token a string' do
      assert_equal({ 'vault' => { 'a' => { 'token' => '12345' } } }, resolve({ 'MKIT_VAULT_A_TOKEN' => '12345' }).to_h)
    end

    it 'ignores a variable that has a name but no known field, or a field but no name' do
      env = resolve({ 'MKIT_VAULT_MKIT_COLOR' => 'x', 'MKIT_VAULT_ADDRESS' => 'x', 'MKIT_VAULT' => 'x' })

      assert_equal({}, env.to_h)
      assert_equal 3, env.warnings.size
    end
  end

  describe 'clients' do
    it 'is a comma separated list of ids, trimmed, with no empty item' do
      result = resolve({ 'MKIT_CLIENTS' => 'a, b,' }).to_h

      assert_equal({ 'clients' => [{ 'id' => 'a' }, { 'id' => 'b' }] }, result)
    end

    it 'is nothing when no id is left' do
      assert_equal({}, resolve({ 'MKIT_CLIENTS' => ' , ' }).to_h)
    end
  end

  it 'ignores an empty value' do
    env = resolve({ 'MKIT_NAME' => '' })

    assert_equal({}, env.to_h)
    assert_empty env.warnings
  end

  it 'ignores what is not MKIT_ in upper case, with no warning' do
    env = resolve({ 'mkit_name' => 'x', 'NAME' => 'y', 'PATH' => '/bin' })

    assert_equal({}, env.to_h)
    assert_empty env.warnings
  end

  it 'warns about a variable that fits no known key, and ignores it' do
    env = resolve({ 'MKIT_NOPE' => '1' })

    assert_equal({}, env.to_h)
    assert_equal 1, env.warnings.size
    assert_match(/MKIT_NOPE/, env.warnings.first)
  end

  it 'warns about a section set as a value, and ignores it' do
    env = resolve({ 'MKIT_POD' => '5' })

    assert_equal({}, env.to_h)
    assert_match(/MKIT_POD/, env.warnings.first)
  end

  it 'refuses a name that fits two keys' do
    keys = { 'a_b' => { 'c' => :leaf }, 'a' => { 'b_c' => :leaf } }
    env = resolve({ 'MKIT_A_B_C' => '1' }, keys: keys)

    assert_equal({}, env.to_h)
    assert_match(/ambiguous/, env.warnings.first)
    assert_match(/MKIT_A_B_C/, env.warnings.first)
  end

  describe 'workflow.steps' do
    let(:steps) { { 'create_pod' => %w[run_container ensure_network] } }

    it 'sets the retries of one step of one workflow' do
      result = resolve({ 'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_RETRIES' => '2' }, steps: steps).to_h

      assert_equal({ 'workflow' => { 'steps' => { 'create_pod' => { 'run_container' => { 'retries' => 2 } } } } }, result)
    end

    it 'sets the backoff, next to the retries of the same step' do
      result = resolve({ 'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_RETRIES' => '2',
                         'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_BACKOFF' => '10' }, steps: steps).to_h

      assert_equal({ 'retries' => 2, 'backoff' => 10 }, result.dig('workflow', 'steps', 'create_pod', 'run_container'))
    end

    it 'warns about a step the workflow does not have' do
      env = resolve({ 'MKIT_WORKFLOW_STEPS_CREATE_POD_NOPE_RETRIES' => '2' }, steps: steps)

      assert_equal({}, env.to_h)
      assert_match(/NOPE_RETRIES/, env.warnings.first)
    end

    it 'warns about a workflow that is not defined, and about a setting that is not retries or backoff' do
      env = resolve({ 'MKIT_WORKFLOW_STEPS_NOPE_RUN_CONTAINER_RETRIES' => '2',
                      'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_SPEED' => '2' }, steps: steps)

      assert_equal({}, env.to_h)
      assert_equal 2, env.warnings.size
    end

    it 'knows no step when it is given none' do
      assert_equal({}, resolve({ 'MKIT_WORKFLOW_STEPS_CREATE_POD_RUN_CONTAINER_RETRIES' => '2' }).to_h)
    end

    it 'lists the steps of the workflow definitions by their names' do
      definition = Class.new(MKIt::Workflow::Definition) do
        workflow_name 'a_flow'
        step(:first) { nil }
        step(:second) { nil }
      end

      assert_equal({ 'a_flow' => %w[first second] }, described_class.steps_of([definition, Class.new(MKIt::Workflow::Definition)]))
    end
  end

  it 'has an entry for every key of config/mkit_config.yml' do
    file = YAML.load_file(File.expand_path('../../config/mkit_config.yml', __dir__)).fetch('mkit')
    commented = %w[workflow.steps pod.environment]
    leaves = lambda do |hash, path|
      hash.flat_map do |key, value|
        value.is_a?(Hash) && !value.empty? ? leaves.call(value, path + [key]) : [(path + [key]).join('.')]
      end
    end

    missing = leaves.call(file, []).reject do |path|
      env = path.split('.').map(&:upcase).join('_')
      resolve({ "MKIT_#{env}" => '1' }).warnings.empty?
    end

    assert_equal [], missing - commented
  end
end
