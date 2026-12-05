# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/models'
require 'mkit/container/errors'
require 'mkit/app/helpers/used_by'
require 'mkit/app/helpers/prune'

describe MKIt::Prune do
  Image = MKIt::Container::Image
  Vol = MKIt::Container::VolumeInfo
  PruneVolume = Struct.new(:name, :ctype)
  PruneService = Struct.new(:id, :name, :image, :volume, :pod)
  PrunePod = Struct.new(:name)
  Summary = MKIt::Container::ContainerSummary

  let(:images) { mock('images') }
  let(:volumes) { mock('volumes') }
  let(:containers) { mock('containers') }
  let(:runtime) { stub('runtime', images: images, volumes: volumes, containers: containers) }
  let(:stopped) { PruneService.new(1, 'db', 'postgres:16', [PruneVolume.new('pgdata', 'docker')], []) }
  let(:prune) { described_class.new(runtime, MKIt::UsedBy.new([stopped])) }

  def image(id, tags, bytes: 100, containers: 0)
    Image.new(id: id, tags: tags, bytes: bytes, shared_size: 0, containers: containers, created_at: nil)
  end

  def volume(name, ref_count: 0, bytes: 10)
    Vol.new(name: name, driver: 'local', mountpoint: '/v', bytes: bytes, ref_count: ref_count, created_at: nil)
  end

  describe '#images' do
    before do
      images.stubs(:list).returns([
        image('sha256:a', ['old:1'], bytes: 300),
        image('sha256:b', [], bytes: 50),
        image('sha256:c', ['web:1'], containers: 1),
        image('sha256:d', ['postgres:16'], bytes: 400),
        image('sha256:e', ['mystery:1'], containers: nil)
      ])
    end

    it 'only offers what no container and no service of mkit uses' do
      result = prune.images(dry_run: true)

      assert_equal ['old:1', 'sha256:b'], result.items.map(&:name)
      assert_equal 350, result.bytes
      assert_empty result.failed
    end

    it 'removes nothing on a dry run' do
      images.expects(:remove).never
      prune.images(dry_run: true)
    end

    it 'removes each tag of an image, or its id when it has none' do
      images.expects(:remove).with('old:1')
      images.expects(:remove).with('sha256:b')
      result = prune.images(dry_run: false)

      assert_equal 350, result.bytes
    end

    it 'reports what the runtime refused and goes on' do
      images.stubs(:remove).with('old:1').raises(MKIt::Container::Error.new('in use', status: 409))
      images.stubs(:remove).with('sha256:b').returns([{}])
      result = prune.images(dry_run: false)

      assert_equal ['sha256:b'], result.items.map(&:name)
      assert_equal [['old:1', 'in use']], result.failed.map { |f| [f.name, f.message] }
      assert_equal 50, result.bytes
    end
  end

  describe '#remove_image' do
    it 'removes every tag of the image' do
      images.expects(:remove).with('a:1')
      images.expects(:remove).with('a:2')
      prune.remove_image(image('sha256:a', ['a:1', 'a:2']))
    end
  end

  describe '#containers' do
    let(:managed) { { 'mkit.managed' => 'true' } }
    let(:running) { PruneService.new(2, 'web', 'nginx', [], [PrunePod.new('web-1'), PrunePod.new('web-2')]) }
    let(:prune) { described_class.new(runtime, MKIt::UsedBy.new([stopped, running])) }

    def container(id, name, state, labels)
      Summary.new(id: id, name: name, image: 'img', state: state, status: state, created_at: nil, labels: labels)
    end

    before do
      containers.stubs(:list).returns([
        container('c1', 'orphan', 'exited', managed),
        container('c2', 'web-2', 'exited', managed),
        container('c3', 'live-orphan', 'running', managed),
        container('c4', 'postgres', 'exited', {}),
        container('c5', 'half', 'created', managed),
        container('c6', 'broken', 'dead', managed),
        container('c7', 'unlabeled', 'exited', nil)
      ])
    end

    it 'only offers the stopped containers of mkit that no pod owns' do
      result = prune.containers(dry_run: true)

      assert_equal %w[orphan half broken], result.items.map(&:name)
      assert_empty result.failed
    end

    it 'removes nothing on a dry run' do
      containers.expects(:remove).never
      prune.containers(dry_run: true)
    end

    it 'removes them by name, the way mkit finds its containers' do
      %w[orphan half broken].each { |name| containers.expects(:remove).with(name) }
      prune.containers(dry_run: false)
    end

    it 'reports what the runtime refused and goes on' do
      containers.stubs(:remove).with('orphan').raises(MKIt::Container::Error.new('busy', status: 409))
      containers.stubs(:remove).with('half')
      containers.stubs(:remove).with('broken')
      result = prune.containers(dry_run: false)

      assert_equal %w[half broken], result.items.map(&:name)
      assert_equal [%w[orphan busy]], result.failed.map { |f| [f.name, f.message] }
    end

    it 'does not know their size, and counts it as zero' do
      assert_equal 0, prune.containers(dry_run: true).bytes
    end
  end

  describe '#volumes' do
    before do
      volumes.stubs(:list).returns([
        volume('scratch', bytes: 20), volume('pgdata', bytes: 900), volume('busy', ref_count: 1), volume('unknown', ref_count: nil)
      ])
    end

    it 'never offers the volume of a service, even a stopped one, nor one in use or not known' do
      result = prune.volumes(dry_run: true)

      assert_equal ['scratch'], result.items.map(&:name)
      assert_equal 20, result.bytes
    end

    it 'removes them one by one' do
      volumes.expects(:remove).with('scratch')
      result = prune.volumes(dry_run: false)

      assert_equal 20, result.bytes
    end

    it 'counts a size that is not known as zero' do
      volumes.stubs(:list).returns([volume('a', bytes: nil)])

      assert_equal 0, prune.volumes(dry_run: true).bytes
    end
  end
end
