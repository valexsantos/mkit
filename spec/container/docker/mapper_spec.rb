# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/mapper'

# The payloads are the ones a real daemon answered (spec/fixtures/docker, recorded with make capture-fixtures).
# The few hand written ones are what a daemon does not give on demand: missing or unexpected fields.
describe MKIt::Container::Docker::Mapper do
  describe '.info' do
    def info(name)
      described_class.info(DockerFixtures.inspect_of(name))
    end

    it 'maps a running container in a network' do
      i = info('running_in_network')

      assert_equal 'web-1', i.name
      assert_equal 64, i.id.size
      assert i.running?
      refute i.tty?
      assert_equal 0, i.exit_code
      assert_nil i.error
      refute i.oom_killed?
      assert_match(/\A\d+\.\d+\.\d+\.\d+\z/, i.ip_on('mkit-net'))
    end

    it 'maps a container with a tty' do
      assert info('tty_running').tty?
    end

    it 'keeps the network of a stopped container, without an ip' do
      i = info('stopped_in_network')

      refute i.running?
      assert_equal 3, i.exit_code
      assert_includes i.addresses, 'mkit-net'
      assert_nil i.ip_on('mkit-net')
    end

    it 'has no ip in a network the container is not in' do
      assert_nil info('running_in_network').ip_on('other')
    end

    it 'maps the exit code of a container that ended by itself' do
      i = info('exited_with_error')

      refute i.running?
      assert_equal 7, i.exit_code
      refute i.oom_killed?
    end

    it 'maps a container killed for using too much memory' do
      i = info('oom_killed')

      assert i.oom_killed?
      assert_equal 137, i.exit_code
    end

    it 'maps why a container could not start: created, exit code 127 and the error of the runtime' do
      i = info('start_failed')

      refute i.running?
      assert_equal 127, i.exit_code
      assert_match(/not-a-command/, i.error)
    end

    it 'tolerates a payload without state, config and network settings' do
      i = described_class.info('Id' => 'x', 'Name' => 'no-slash')

      assert_equal 'no-slash', i.name
      refute i.running?
      refute i.tty?
      assert_empty i.addresses
    end

    it 'tolerates a container without networks' do
      i = described_class.info('Id' => 'x', 'Name' => '/db', 'State' => { 'Running' => false },
                               'NetworkSettings' => { 'Networks' => {} })

      assert_empty i.addresses
      assert_nil i.ip_on('mkit')
    end
  end

  describe '.event' do
    def events(name)
      DockerFixtures.events_of(name).map { |payload| described_class.event(payload) }
    end

    def of_container(events)
      events.select { |e| e.kind == :container }
    end

    it 'maps the lifecycle of a container in a network, the network is connected before the start' do
      seen = events('lifecycle_in_network').map { |e| [e.kind, e.action] }

      assert_equal [%i[container create], %i[network connect], %i[container start], %i[container kill],
                    %i[network disconnect], %i[container stop], %i[container die], %i[container destroy]], seen
    end

    it 'gives the same container id to its container and network events' do
      ids = events('lifecycle_in_network').map(&:container_id).uniq

      assert_equal 1, ids.size
      assert_equal 64, ids.first.size
    end

    it 'maps the name of the container, not of the network event' do
      names = events('lifecycle_in_network').map { |e| [e.kind, e.container_name] }.uniq

      assert_equal [[:container, 'web-1'], [:network, nil]], names
    end

    it 'maps the exit code of the die event, and no exit code for the others' do
      list = of_container(events('lifecycle_in_network'))

      assert_equal 3, list.find { |e| e.action == :die }.exit_code
      assert_equal [nil], list.reject { |e| e.action == :die }.map(&:exit_code).uniq
    end

    it 'maps the oom event, which comes before the die with the exit code 137' do
      list = of_container(events('oom_killed'))

      assert_equal %i[create start oom die], list.map(&:action)
      assert_equal 137, list.last.exit_code
    end

    it 'maps the exit code of a container that ended by itself' do
      assert_equal 7, of_container(events('exited_with_error')).find { |e| e.action == :die }.exit_code
    end

    it 'has no die event when the container could not start' do
      refute_includes events('start_failed').map(&:action), :die
    end

    it 'drops the arguments of the action' do
      assert_equal %i[create start exec_create exec_start exec_die], of_container(events('exec')).map(&:action)
    end

    it 'keeps other kinds of event, without a container' do
      e = events('image_pull').first

      assert_equal [:image, :pull, nil, nil], [e.kind, e.action, e.container_id, e.container_name]
    end

    it 'has no top level id: the container is the id of the actor' do
      DockerFixtures.events_of('lifecycle_in_network').each { |payload| refute payload.key?('id') }
    end

    it 'uses the top level id when the event brings one' do
      e = described_class.event('Type' => 'container', 'Action' => 'start', 'id' => 'top',
                                'Actor' => { 'ID' => 'actor', 'Attributes' => { 'name' => 'web' } })

      assert_equal 'top', e.container_id
    end

    it 'tolerates an event without actor' do
      e = described_class.event('Type' => 'container', 'Action' => 'start')

      assert_nil e.container_name
      assert_nil e.container_id
    end
  end
end
