# frozen_string_literal: true

require 'spec_helper'
require 'mkit/ctypes'
require 'mkit/app/helpers/used_by'

describe MKIt::UsedBy do
  FakeVol = Struct.new(:name, :ctype)
  FakePodName = Struct.new(:name)
  UsedService = Struct.new(:id, :name, :image, :volume, :pod, :pods_network)

  def service(id, name, image: 'nginx', volumes: [], pods: [], network: 'mkit')
    UsedService.new(id, name, image, volumes, pods.map { |p| FakePodName.new(p) }, network)
  end

  def docker(name)
    FakeVol.new(name, MKIt::CType::DOCKER_STORAGE.to_s)
  end

  describe '#network' do
    it 'finds the services whose pods run in the network' do
      used = described_class.new([service(1, 'web'), service(2, 'db', network: 'backend'), service(3, 'api')])

      assert_equal [1, 3], used.network('mkit').map { |s| s['service_id'] }
      assert_empty used.network('compose_default')
    end
  end

  describe '#image' do
    it 'finds the services that use one of the tags' do
      used = described_class.new([service(1, 'web', image: 'nginx:1.25'), service(2, 'db', image: 'postgres:16')])

      assert_equal [{ 'service_id' => 1, 'service_name' => 'web' }], used.image(['nginx:1.25', 'nginx:stable'])
    end

    it 'takes an image without a tag as :latest' do
      used = described_class.new([service(1, 'web', image: 'nginx')])

      assert_equal [1], used.image(['nginx:latest']).map { |s| s['service_id'] }
    end

    it 'does not take the port of a registry for a tag' do
      used = described_class.new([service(1, 'web', image: 'repo:5000/app')])

      assert_equal [1], used.image(['repo:5000/app:latest']).map { |s| s['service_id'] }
    end

    it 'lists every service that uses it' do
      used = described_class.new([service(1, 'a', image: 'nginx:1'), service(2, 'b', image: 'nginx:1')])

      assert_equal [1, 2], used.image(['nginx:1']).map { |s| s['service_id'] }
    end

    it 'is empty for an image no service uses, or without tags' do
      used = described_class.new([service(1, 'web', image: 'nginx:1')])

      assert_equal [], used.image(['redis:7'])
      assert_equal [], used.image([])
    end
  end

  describe '#volume' do
    it 'finds the services that mount a docker volume of that name' do
      used = described_class.new([service(1, 'db', volumes: [docker('data')]), service(2, 'web')])

      assert_equal [{ 'service_id' => 1, 'service_name' => 'db' }], used.volume('data')
    end

    it 'does not take a local directory for a volume of the same name' do
      local = FakeVol.new('data', MKIt::CType::LOCAL_STORAGE.to_s)

      assert_equal [], described_class.new([service(1, 'db', volumes: [local])]).volume('data')
    end
  end

  describe '#container' do
    it 'finds the pod and its service' do
      used = described_class.new([service(1, 'web', pods: %w[web-1 web-2])])

      assert_equal({ 'service_id' => 1, 'service_name' => 'web', 'pod' => 'web-2' }, used.container('web-2'))
    end

    it 'is nil for a container that is not a pod of mkit' do
      assert_nil described_class.new([service(1, 'web', pods: ['web-1'])]).container('someone-elses')
    end
  end
end
