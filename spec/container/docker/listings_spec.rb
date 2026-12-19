# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/api'

# The payloads are the ones a real daemon answered (spec/fixtures/docker); the hand written ones are what an older
# daemon says or what a daemon does not give on demand.
describe 'Docker listings' do
  M = MKIt::Container::Docker::Mapper

  def listing(name)
    DockerFixtures.listing(name)
  end

  describe 'Mapper.container_summary' do
    let(:summary) { M.container_summary(listing('containers').find { |c| c['Names'] == ['/web-0'] }) }

    it 'maps name (without the slash), image, state and status' do
      assert_equal 'web-0', summary.name
      assert_equal 'alpine:3.20', summary.image
      assert_equal 'running', summary.state
      assert_match(/\AUp/, summary.status)
      assert_equal 64, summary.id.size
    end

    it 'maps the creation time to a Time' do
      assert_kind_of Time, summary.created_at
    end

    it 'maps the labels, none when the runtime says none' do
      with = M.container_summary('Id' => 'a', 'Names' => ['/x'], 'Labels' => { 'mkit.managed' => 'true' })
      without = M.container_summary('Id' => 'b', 'Names' => ['/y'], 'Labels' => nil)

      assert_equal({ 'mkit.managed' => 'true' }, with.labels)
      assert_equal({}, without.labels)
    end
  end

  describe 'Mapper.image' do
    let(:image) { M.image(listing('images').first) }

    it 'maps tags, size and how many containers use it' do
      assert_equal ['alpine:3.20'], image.tags
      assert_equal 12_182_311, image.bytes
      assert_equal 1, image.containers
      assert_kind_of Time, image.created_at
    end

    it 'has no shared size when the daemon did not work it out (-1)' do
      assert_nil image.shared_size
    end

    it 'maps an image without tags' do
      assert_equal [], M.image('Id' => 'sha256:x', 'RepoTags' => nil, 'Size' => 1).tags
    end
  end

  describe 'Mapper.volume_info' do
    it 'maps the volume with its usage' do
      v = M.volume_info(listing('volumes_usage')['Volumes'].first)

      assert_equal 'data-1', v.name
      assert_equal 'local', v.driver
      assert_match(%r{/data-1/_data\z}, v.mountpoint)
      assert_equal [0, 1], [v.bytes, v.ref_count]
      assert_kind_of Time, v.created_at
    end

    it 'has no size and no ref count in the plain volume list' do
      v = M.volume_info(listing('volumes')['Volumes'].first)

      assert_equal 'data-1', v.name
      assert_nil v.bytes
      assert_nil v.ref_count
    end
  end

  describe 'Mapper.system_info' do
    let(:info) { M.system_info(listing('system_info'), listing('version')) }

    it 'maps the daemon' do
      assert_equal 'docker-host', info.name
      assert_equal '29.10.1', info.version
      assert_equal '1.57', info.api_version
      assert_equal %w[overlayfs /var/lib/docker], [info.driver, info.root_dir]
      assert_equal 1, info.cpus
      assert_operator info.memory, :>, 0
      assert_equal [1, 1, 1], [info.containers_total, info.containers_running, info.images]
    end
  end

  describe 'Mapper.disk_usage' do
    let(:usage) { M.disk_usage(listing('system_df')) }

    it 'maps what the daemon worked out, by kind' do
      assert_equal [1, 1, 12_191_537, 0], usage.images.to_a
      assert_equal [1, 1, 8192, 0], usage.containers.to_a
    end

    it 'counts as zero what the daemon leaves out of the answer' do
      assert_equal [1, 1, 0, 0], usage.volumes.to_a
      assert_equal [0, 0, 0, 0], usage.build_cache.to_a
    end

    it 'works the numbers out from the objects for a daemon that does not report them' do
      old = { 'Images' => [{ 'Size' => 100, 'Containers' => 1 }, { 'Size' => 50, 'Containers' => 0 }],
              'Containers' => [{ 'SizeRw' => 7, 'State' => 'running' }, { 'SizeRw' => 3, 'State' => 'exited' }],
              'Volumes' => [{ 'UsageData' => { 'Size' => 20, 'RefCount' => 0 } }, { 'UsageData' => { 'Size' => -1, 'RefCount' => 1 } }],
              'BuildCache' => nil }
      usage = M.disk_usage(old)

      assert_equal [2, 1, 150, 50], usage.images.to_a
      assert_equal [2, 1, 10, 3], usage.containers.to_a
      assert_equal [2, 1, 20, 20], usage.volumes.to_a
      assert_equal [0, 0, 0, 0], usage.build_cache.to_a
    end
  end

  describe 'the Docker classes' do
    let(:client) { mock('client') }

    it 'Containers#list asks for all the containers' do
      client.expects(:get).with('/containers/json', all: 1).returns(listing('containers'))
      list = MKIt::Container::Docker::Containers.new(client).list

      assert_equal 1, list.size
      assert(list.all? { |c| c.is_a?(MKIt::Container::ContainerSummary) })
    end

    it 'Images#list lists the images' do
      client.expects(:get).with('/images/json').returns(listing('images'))

      assert_equal [['alpine:3.20']], MKIt::Container::Docker::Images.new(client).list.map(&:tags)
    end

    it 'Volumes#list asks the usage report for the volumes only' do
      client.expects(:get).with('/system/df', type: 'volume').returns(listing('volumes_usage'))

      assert_equal %w[data-1], MKIt::Container::Docker::Volumes.new(client).list.map(&:name)
    end

    it 'lists are empty when the daemon says nothing' do
      client.stubs(:get).returns(nil)

      assert_equal [], MKIt::Container::Docker::Containers.new(client).list
      assert_equal [], MKIt::Container::Docker::Images.new(client).list
      assert_equal [], MKIt::Container::Docker::Volumes.new(client).list
    end

    it 'System#info reads the info and the version' do
      client.expects(:get).with('/info').returns(listing('system_info'))
      client.expects(:get).with('/version').returns(listing('version'))

      assert_equal '1.57', MKIt::Container::Docker::System.new(client).info.api_version
    end

    it 'System#ping asks the daemon if it answers, and raises when it does not' do
      client.expects(:get_raw).with('/_ping', {}, read_timeout: 3).returns('OK')
      assert_equal true, MKIt::Container::Docker::System.new(client).ping

      client.stubs(:get_raw).raises(MKIt::Container::Error, 'cannot reach socket')
      assert_raises(MKIt::Container::Error) { MKIt::Container::Docker::System.new(client).ping }
    end

    it 'System#usage reads the usage report' do
      client.expects(:get).with('/system/df').returns(listing('system_df'))

      assert_equal 1, MKIt::Container::Docker::System.new(client).usage.containers.total
    end
  end
end
