# frozen_string_literal: true

require 'spec_helper'
require 'mkit/config/initializers/001_hash'
require 'mkit/app/helpers/migrations_helper'

# `mkit migrate`: a definition written for an older MKIt, in the form of this one
describe MKIt::MigrationsHelper do
  let(:migrator) { Class.new { include MKIt::MigrationsHelper }.new }

  def migrate(service) = migrator.migrate_service('service' => service)['service']

  it 'leaves a definition that is already in the current form as it is' do
    service = { 'name' => 'web', 'image' => 'i', 'resources' => { 'limits' => { 'memory' => '256Mi' } },
                'volumes' => ['volume://data:/data', '/etc/app:/etc/app:ro'], 'ingress' => { 'frontend' => [], 'backend' => [] } }

    assert_equal service, migrate(Marshal.load(Marshal.dump(service)))
  end

  it 'does not need the old ports: a definition without them is not an error' do
    assert_equal({ 'name' => 'web' }, migrate('name' => 'web'))
  end

  it 'turns the old ports into an ingress' do
    service = migrate('name' => 'web', 'ports' => ['80:8080:http:roundrobin'])

    refute service.key?('ports')
    assert_equal 'frontend-80', service['ingress']['frontend'].first['name']
  end

  it 'keeps the ingress it has, and drops the ports that were left' do
    service = migrate('name' => 'web', 'ingress' => { 'frontend' => ['x'] }, 'ports' => ['80:8080:http:roundrobin'])

    assert_equal({ 'frontend' => ['x'] }, service['ingress'])
    refute service.key?('ports')
  end

  it 'writes the memory in Mi (an m was MiB), in the limits and in the requests' do
    service = migrate('resources' => { 'limits' => { 'cpu' => '250m', 'memory' => '512m' }, 'requests' => { 'memory' => '256m', 'cpu' => '100m' } })

    assert_equal({ 'limits' => { 'cpu' => '250m', 'memory' => '512Mi' }, 'requests' => { 'memory' => '256Mi', 'cpu' => '100m' } },
                 service['resources'])
  end

  it 'drops memory_swap: the memory is the total' do
    service = migrate('resources' => { 'limits' => { 'memory' => '512m', 'memory_swap' => '1024m' } })

    assert_equal({ 'memory' => '512Mi' }, service['resources']['limits'])
  end

  it 'writes docker:// volumes as volume://' do
    service = migrate('volumes' => ['docker://data:/data', '/etc/app:/etc/app', 'docker://logs:/logs:ro'])

    assert_equal ['volume://data:/data', '/etc/app:/etc/app', 'volume://logs:/logs:ro'], service['volumes']
  end

  it 'drops the restart (the supervisor restarts the pods; it was never read)' do
    refute migrate('name' => 'web', 'restart' => 'always').key?('restart')
  end
end
