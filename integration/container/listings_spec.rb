# frozen_string_literal: true

require 'support'

describe 'Container::Docker listings and system (real daemon)' do
  it 'lists a container that was just created, with its image and state' do
    name = unique(:containers)
    start_container(name: name)
    found = containers.list.find { |c| c.name == name }

    assert found
    assert_equal Integration::IMAGE, found.image
    assert_equal 'running', found.state
  end

  it 'lists a container that is not running' do
    name = unique(:containers)
    containers.stop(start_container(name: name))

    assert_equal 'exited', containers.list.find { |c| c.name == name }.state
  end

  it 'lists the image of a container with its tag and the containers that use it' do
    start_container
    image = api.images.list.find { |i| i.tags.include?(Integration::IMAGE) }

    assert image
    assert_operator image.bytes, :>, 0
    assert_operator image.containers, :>=, 1
  end

  it 'lists a volume with its usage' do
    name = unique(:volumes)
    volumes.create(name)
    volume = volumes.list.find { |v| v.name == name }

    assert_equal 'local', volume.driver
    assert_equal 0, volume.ref_count
    assert_kind_of Integer, volume.bytes
  end

  it 'counts the container that uses a volume in its ref count' do
    name = unique(:volumes)
    start_container(binds: [Integration::FakeVolume.new(name, '/data')])

    assert_equal 1, volumes.list.find { |v| v.name == name }.ref_count
  end

  it 'reports the daemon' do
    info = api.system.info

    refute_empty info.version
    refute_empty info.api_version
    refute_empty info.driver
    assert_operator info.cpus, :>=, 1
  end

  it 'reports what the daemon stores by kind, with what is in use' do
    start_container
    usage = api.system.usage

    assert_operator usage.images.total, :>=, 1
    assert_operator usage.images.active, :>=, 1
    assert_operator usage.images.bytes, :>, 0
    assert_operator usage.containers.total, :>=, 1
    assert_equal 0, usage.images.reclaimable if usage.images.total == usage.images.active
  end
end
