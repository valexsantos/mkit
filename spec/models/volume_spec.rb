# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
class Service < ActiveRecord::Base; end unless defined?(Service)
require 'mkit/app/model/volume'

ActiveRecord::Schema.define do
  create_table :volumes, force: true do |t|
    t.integer :service_id
    t.string :name
    t.string :path
    t.string :ctype
    t.boolean :read_only, default: false, null: false
    t.integer :version
  end
end

describe Volume do
  it 'builds a volume and keeps its public format' do
    v = Volume.create(nil, 'volume://data:/var/data')
    assert_equal ['data', '/var/data', 'docker'], [v.name, v.path, v.ctype.to_s]
    assert_equal 'volume://data:/var/data', v.uri
  end

  it 'takes docker:// for the same volume, and says it as volume://' do
    v = Volume.create(nil, 'docker://data:/var/data')
    assert_equal ['data', '/var/data', 'docker'], [v.name, v.path, v.ctype.to_s]
    assert_equal 'volume://data:/var/data', v.uri
  end

  it 'reads and writes by default' do
    refute Volume.create(nil, '/srv:/data').read_only
  end

  it 'is read only with :ro, in a bind and in a managed volume, and says it' do
    bind = Volume.create(nil, '/srv:/data:ro')
    assert_equal ['/srv', '/data', true, '/srv:/data:ro'], [bind.name, bind.path, bind.read_only, bind.uri]
    managed = Volume.create(nil, 'volume://data:/var/data:ro')
    assert_equal ['/var/data', true, 'volume://data:/var/data:ro'], [managed.path, managed.read_only, managed.uri]
  end

  it 'refuses a mode that is not ro' do
    %w[rw z foo].each do |mode|
      error = assert_raises(MKIt::InvalidConfigurationException) { Volume.create(nil, "/srv:/data:#{mode}") }
      assert_match(/volume .* mode '#{mode}' is not known \(ro\)/, error.message)
    end
  end

  it 'builds a local volume' do
    v = Volume.create(nil, '/srv:/data')
    assert_equal 'local', v.ctype.to_s
    assert_equal '/srv:/data', v.uri
  end

  it 'creates the docker volume on deploy and nothing for a local one' do
    volumes = mock('volumes')
    volumes.expects(:create).with('data')
    MKIt::Container::Registry.stubs(:api).returns(stub(volumes: volumes))
    Volume.create(nil, 'volume://data:/x').deploy
    Volume.create(nil, '/srv:/x').deploy
  end

  it 'refuses an unknown scheme' do
    assert_raises(MKIt::Discovery::UnknownScheme) { Volume.create(nil, 'vault://a:/x') }
  end
end
