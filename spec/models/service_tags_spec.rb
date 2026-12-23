# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.text :tags, default: '[]', null: false
  end
end

describe Service do
  let(:service) { described_class.create!(name: 'web') }

  before { Service.delete_all }

  def configure(config)
    service.configure_tags(config)
    service.save!
  end

  describe '#configure_tags' do
    it 'keeps the tags of the definition, once each and in the order given' do
      configure('tags' => %w[load-test kafka load-test])

      assert_equal %w[load-test kafka], service.reload.tags
    end

    it 'is a service with no tags when the definition has none' do
      assert_equal [], service.tags
    end

    it 'removes the tags a later definition leaves out, and says which' do
      configure('tags' => %w[a b c])
      configure('tags' => %w[b])

      assert_equal %w[b], service.reload.tags
      assert_equal %w[a c], service.removed_tags
    end

    it 'removes them all when the definition has no tags' do
      configure('tags' => %w[a])
      configure({})

      assert_equal [], service.reload.tags
      assert_equal %w[a], service.removed_tags
    end

    it 'rejects a tag that does not follow the rule, before changing anything' do
      configure('tags' => %w[a])

      assert_raises(MKIt::InvalidConfigurationException) { service.configure_tags('tags' => ['Load Test']) }
      assert_equal %w[a], service.reload.tags
    end
  end

  describe '#retag!' do
    it 'adds and removes tags, and returns the ones the service has' do
      configure('tags' => %w[a b])

      assert_equal %w[b c], service.retag!(add: 'c', remove: %w[a])
      assert_equal %w[b c], service.reload.tags
    end

    it 'does not add a tag twice' do
      configure('tags' => %w[a])

      assert_equal %w[a], service.retag!(add: %w[a])
    end

    it 'saves nothing when one of the tags is not valid' do
      configure('tags' => %w[a])

      assert_raises(MKIt::InvalidConfigurationException) { service.retag!(add: %w[ok NOT_OK]) }
      assert_equal %w[a], service.reload.tags
    end

    it 'refuses more than ten tags' do
      assert_raises(MKIt::InvalidConfigurationException) { service.retag!(add: (1..11).map { |i| "t#{i}" }) }
    end
  end

  describe '.tagged' do
    it 'finds the services that have every tag asked for, and all of them when none is asked' do
      described_class.create!(name: 'one', tags: %w[a b])
      described_class.create!(name: 'two', tags: %w[b])

      assert_equal %w[one], described_class.tagged('a,b').map(&:name)
      assert_equal %w[one two], described_class.tagged('b').map(&:name).sort
      assert_equal %w[one two], described_class.tagged(nil).map(&:name).sort
      assert_empty described_class.tagged('zzz')
    end
  end

  describe '.validate_keys' do
    it 'accepts tags as a key of the definition' do
      Service.validate_keys('name' => 'web', 'tags' => ['a'])
    end
  end
end
