# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'mkit/config/initializers/001_hash'
require 'mkit/app/model/resource'

ActiveRecord::Schema.define do
  create_table :resources, force: true do |t|
    t.string :service_id
    t.integer :min_replicas, default: 1
    t.integer :max_replicas, default: 1
    t.string :cpu_limits
    t.string :memory_limits
    t.string :cpu_requests
    t.string :memory_requests
  end
end

describe Resource do
  def build(yaml)
    described_class.create(yaml)
  end

  def invalid(yaml, message)
    err = assert_raises(MKIt::InvalidConfigurationException) { described_class.validate(yaml) }
    assert_match(/#{Regexp.escape(message)}/, err.message)
  end

  describe 'replicas' do
    it 'defaults to a single replica without a resources section' do
      r = build(nil)
      assert_equal [1, 1], [r.min_replicas, r.max_replicas]
    end

    it 'defaults max_replicas to min_replicas' do
      r = build('min_replicas' => 3)
      assert_equal [3, 3], [r.min_replicas, r.max_replicas]
    end

    it 'defaults min_replicas to 1' do
      r = build('max_replicas' => 4)
      assert_equal [1, 4], [r.min_replicas, r.max_replicas]
    end

    it 'rejects replicas lower than 1' do
      invalid({ 'min_replicas' => 0 }, 'min_replicas must be bigger or equal than 1')
      invalid({ 'max_replicas' => 0 }, 'max_replicas must be bigger or equal than 1')
    end

    it 'rejects min_replicas bigger than max_replicas' do
      invalid({ 'min_replicas' => 3, 'max_replicas' => 2 }, 'max_replicas must be bigger or equal than min_replicas')
    end
  end

  describe 'requests' do
    it 'reads cpu and memory' do
      r = build('requests' => { 'cpu' => '250m', 'memory' => '256Mi' })
      assert_equal %w[250m 256Mi], [r.cpu_requests, r.memory_requests]
    end

    it 'has no requests by default, and says only the ones there are in to_h' do
      assert_nil build('min_replicas' => 1).cpu_requests
      refute build('min_replicas' => 1).to_h.key?('requests')
      assert_equal({ 'cpu' => '250m' }, build('requests' => { 'cpu' => '250m' }).to_h['requests'])
    end

    it 'rejects a key it does not know, and a memory_swap (there is no such request)' do
      invalid({ 'requests' => { 'ram' => '1Gi' } }, "resource requests has an unknown key 'ram' (cpu, memory)")
      invalid({ 'requests' => { 'memory_swap' => '1Gi' } }, "resource requests has an unknown key 'memory_swap'")
    end

    it 'rejects an amount that is not one' do
      invalid({ 'requests' => { 'cpu' => '0.5' } }, 'cpu requests must match')
      invalid({ 'requests' => { 'memory' => '1G' } }, 'memory requests must match')
    end

    it 'rejects a request above its limit, in any unit' do
      invalid({ 'requests' => { 'cpu' => '500m' }, 'limits' => { 'cpu' => '250m' } }, 'cpu requests must be less or equal than its limits')
      invalid({ 'requests' => { 'memory' => '2Gi' }, 'limits' => { 'memory' => '1024Mi' } }, 'memory requests must be less or equal')
    end

    it 'accepts a request equal to its limit, or with no limit to compare' do
      assert build('requests' => { 'memory' => '1Gi' }, 'limits' => { 'memory' => '1024Mi' })
      assert build('requests' => { 'cpu' => '500m' })
    end
  end

  describe 'limits' do
    it 'reads cpu and memory' do
      r = build('limits' => { 'cpu' => '250m', 'memory' => '512Mi' })
      assert_equal %w[250m 512Mi], [r.cpu_limits, r.memory_limits]
    end

    it 'refuses memory_swap: limits.memory is already the total, memory and swap' do
      invalid({ 'limits' => { 'memory' => '512Mi', 'memory_swap' => '1024Mi' } },
              "resource limits has an invalid field 'memory_swap', use limits.memory: it is already the total (memory and swap)")
    end

    it 'has no limits by default' do
      r = build('min_replicas' => 1)
      assert_nil r.cpu_limits
      assert_nil r.memory_limits
    end

    %w[cpu memory].each do |name|
      ['250', '250M', 'm', 'abc5m', '5mb', '2.5m', '-5m', ' 5m', "5m\nx"].each do |value|
        it "rejects #{name}: #{value.inspect}" do
          invalid({ 'limits' => { name => value } }, "#{name} limits must match")
        end
      end

      it "rejects a numeric #{name}" do
        invalid({ 'limits' => { name => 500 } }, "#{name} limits must match")
      end
    end

    it 'accepts the memory in Mi and Gi as well as in m' do
      assert_equal %w[1Gi 2048Mi], %w[1Gi 2048Mi].map { |m| build('limits' => { 'memory' => m }).memory_limits }
    end

    it 'does not take an m for the memory (it is a milli: write Mi)' do
      invalid({ 'limits' => { 'memory' => '512m' } }, "memory limits must match '\\d+Mi' or '\\d+Gi'")
      invalid({ 'requests' => { 'memory' => '256m' } }, "memory requests must match '\\d+Mi' or '\\d+Gi'")
    end

    it 'does not take Mi or Gi for a cpu' do
      invalid({ 'limits' => { 'cpu' => '1Gi' } }, 'cpu limits must match')
    end

    it 'rejects a key it does not know (a typo is not ignored)' do
      invalid({ 'limits' => { 'ram' => '1Gi' } }, "resource limits has an unknown key 'ram' (cpu, memory)")
    end

    it 'rejects limits that are not a map' do
      invalid({ 'limits' => '1Gi' }, 'resource limits must be a map')
    end

    it 'accepts a single limit' do
      r = build('limits' => { 'memory' => '64Mi' })
      assert_equal '64Mi', r.memory_limits
      assert_nil r.cpu_limits
    end
  end

  describe '.replicas' do
    it 'reads a number of replicas from an integer or from its text' do
      assert_equal 3, described_class.replicas(3)
      assert_equal 4, described_class.replicas('4')
    end

    [0, -1, 'a', '2.5', 2.5, nil, ''].each do |value|
      it "refuses #{value.inspect}" do
        err = assert_raises(MKIt::InvalidConfigurationException) { described_class.replicas(value) }
        assert_match(/replicas must be a whole number, 1 or more/, err.message)
      end
    end
  end

  describe '#bounds!' do
    it 'saves the min and the max' do
      r = described_class.create!(min_replicas: 1, max_replicas: 5)
      r.bounds!(2, 6)

      assert_equal [2, 6], [r.reload.min_replicas, r.max_replicas]
    end
  end

  describe '.scale_request' do
    it 'keeps what is given, as numbers (a text of a request too), and nothing else' do
      assert_equal({ replicas: 3 }, described_class.scale_request(replicas: '3'))
      assert_equal({ min_replicas: 2 }, described_class.scale_request(min_replicas: 2, max_replicas: ''))
      assert_equal({ replicas: 3, min_replicas: 2, max_replicas: 5 },
                   described_class.scale_request(replicas: 3, min_replicas: '2', max_replicas: '5'))
    end

    it 'refuses a request with none of them' do
      error = assert_raises(MKIt::InvalidConfigurationException) { described_class.scale_request }
      assert_match(/replicas, --min or --max/, error.message)
    end

    it 'refuses what is not a whole number, 1 or more' do
      [{ replicas: 0 }, { replicas: 'x' }, { min_replicas: 2.5 }, { max_replicas: -1 }].each do |args|
        error = assert_raises(MKIt::InvalidConfigurationException) { described_class.scale_request(**args) }
        assert_match(/#{args.keys.first} must be a whole number/, error.message)
      end
    end
  end
end
