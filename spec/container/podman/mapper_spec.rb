# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/podman/mapper'
require 'mkit/container/docker/stream_demux'

# The payloads are the ones a real Podman answered (spec/fixtures/podman, see its README).
describe MKIt::Container::Podman::Mapper do
  describe '.info' do
    def info(name)
      described_class.info(PodmanFixtures.inspect_of(name))
    end

    it 'maps a running container in a network, with its address' do
      i = info('running_in_network')

      assert_equal 'web-1', i.name
      assert i.running?
      refute i.tty?
      assert_match(/\A\d+\.\d+\.\d+\.\d+\z/, i.ip_on('mkit-net'))
    end

    it 'has the address of the container at the moment its start event is read' do
      assert_match(/\A\d+\.\d+\.\d+\.\d+\z/, info('at_start_event').ip_on('mkit-net'))
    end

    it 'keeps the network of a stopped container, without an address' do
      i = info('stopped_in_network')

      refute i.running?
      assert_includes i.addresses, 'mkit-net'
      assert_nil i.ip_on('mkit-net')
    end

    it 'maps the exit code of a container that ended by itself' do
      i = info('exited_with_error')

      refute i.running?
      assert_equal 7, i.exit_code
    end

    it 'maps a container that ran out of memory by its exit code: Podman does not set OOMKilled' do
      i = info('oom_killed')

      assert_equal 137, i.exit_code
      refute i.oom_killed?
    end

    it 'maps why a container could not start: it was created and the runtime says why' do
      i = info('start_failed')

      refute i.running?
      assert_match(/not-a-command/, i.error)
    end

    it 'gives the address on the network `bridge`: inside the container Podman calls its default network `podman`' do
      i = info('in_default_network')

      assert_match(/\A\d+\.\d+\.\d+\.\d+\z/, i.ip_on('bridge'))
    end

    it 'also gives it under `podman`, for a service that names the network that way' do
      i = info('in_default_network')

      assert_equal i.ip_on('bridge'), i.ip_on('podman')
    end

    it 'leaves the other networks as they are named' do
      assert_includes info('running_in_network').addresses.keys, 'mkit-net'
    end

    it 'maps a container with a tty' do
      assert info('tty_running').tty?
    end
  end

  describe '.event' do
    def events(name)
      PodmanFixtures.events_of(name).map { |payload| described_class.event(payload) }
    end

    it 'reports the removal of a container as destroy, like Docker does' do
      actions = events('lifecycle_in_network').map(&:action)

      assert_equal %i[create init start die cleanup destroy], actions
    end

    it 'keeps the container, its name and the exit code of the removed container' do
      list = events('lifecycle_in_network')

      assert_equal 1, list.map(&:container_id).uniq.size
      assert_equal 'web-1', list.last.container_name
      assert_equal 3, list.find { |e| e.action == :die }.exit_code
    end

    it 'maps the exit code of a container that ended by itself' do
      assert_equal 7, events('exited_with_error').find { |e| e.action == :die }.exit_code
    end

    it 'has no die event when the container could not start' do
      assert_equal %i[create], events('start_failed').map(&:action)
    end

    it 'drops what Podman adds to the action of an exec' do
      assert_equal %i[create init start exec exec_died], events('exec').map(&:action)
    end
  end

  it 'answers everything Docker::Mapper does: the Docker classes ask the mapper they are given' do
    asked = %i[info event container_summary network image volume_info system_info disk_usage]

    assert_empty asked.reject { |name| described_class.respond_to?(name) }
  end

  describe '.system_info and .disk_usage' do
    it 'maps what Podman says about itself' do
      info = described_class.system_info(PodmanFixtures.listing('system_info'), PodmanFixtures.listing('version'))

      assert_equal '4.9.3', info.version
      assert_equal '1.41', info.api_version
      assert_equal 'overlay', info.driver
    end

    it 'works the usage out from the objects: Podman reports no totals' do
      usage = described_class.disk_usage(PodmanFixtures.listing('system_df'))

      assert_equal 1, usage.images.total
      assert_equal 1, usage.containers.total
      assert_equal 1, usage.containers.active
    end
  end

  describe 'the logs' do
    it 'are the multiplexed frames of Docker' do
      text = +''
      decoder = MKIt::Container::Docker::StreamDemux.new
      decoder.feed(PodmanFixtures.logs('multiplexed')) { |t| text << t }
      decoder.flush { |t| text << t }

      assert_includes text, 'to-stdout'
      assert_includes text, 'to-stderr'
    end
  end

  describe '.image' do
    it 'names the image as the service does, not with the registry Podman qualifies it with' do
      image = described_class.image(PodmanFixtures.listing('images').first)

      assert_equal ['alpine:3.20'], image.tags
    end

    it 'only drops docker.io: other registries and user images keep their name' do
      tags = ['docker.io/library/nginx:1', 'docker.io/myorg/app:2', 'quay.io/x/y:3', 'localhost:5000/z:4']
      image = described_class.image('Id' => 'x', 'RepoTags' => tags)

      assert_equal ['nginx:1', 'myorg/app:2', 'quay.io/x/y:3', 'localhost:5000/z:4'], image.tags
    end
  end

  describe '.container_summary' do
    it 'names the image of the container as the service does' do
      summary = described_class.container_summary(PodmanFixtures.listing('containers').first)

      assert_equal 'alpine:3.20', summary.image
      assert_equal 'web-0', summary.name
    end
  end

  describe '.volume_info' do
    it 'maps the usage report of the volumes, which has no driver and no mountpoint' do
      volume = described_class.volume_info(PodmanFixtures.listing('volumes_usage')['Volumes'].first)

      assert_equal 'data-1', volume.name
      assert_equal 'local', volume.driver
      assert_nil volume.mountpoint
      assert_equal 1, volume.ref_count
    end
  end
end
