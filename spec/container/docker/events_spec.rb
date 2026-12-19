# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/events'

describe MKIt::Container::Docker::Events do
  it 'yields the events of the stream as Container::Event' do
    payloads = DockerFixtures.events_of('lifecycle_in_network')
    client = mock('client')
    client.expects(:stream).with('/events', {}).multiple_yields(*payloads.map { |p| [p] })
    got = []
    described_class.new(client).each { |e| got << e }

    assert(got.all? { |e| e.is_a?(MKIt::Container::Event) })
    assert_equal %i[container network container container network container container container], got.map(&:kind)
    assert_equal 1, got.map(&:container_id).uniq.size
  end

  it 'maps with the mapper it is given' do
    mapper = mock('mapper')
    mapper.expects(:event).with({ 'a' => 1 }).returns(:mapped)
    client = mock('client')
    client.expects(:stream).with('/events', {}).yields('a' => 1)
    got = []
    described_class.new(client, mapper: mapper).each { |e| got << e }

    assert_equal [:mapped], got
  end

  describe 'since' do
    it 'asks for the events from that moment on (the runtime replays what happened since)' do
      client = mock('client')
      client.expects(:stream).with('/events', { since: '1797670038.500000' }).yields('a' => 1)
      mapper = stub(event: :mapped)
      got = []
      described_class.new(client, mapper: mapper).each(since: Time.at(1_797_670_038.5)) { |e| got << e }

      assert_equal [:mapped], got
    end
  end
end
