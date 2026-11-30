# frozen_string_literal: true

require 'spec_helper'
require 'mkit/container/docker/events'

describe MKIt::Container::Docker::Events do
  it 'yields the events of the stream as Container::Event' do
    payloads = DockerFixtures.events_of('lifecycle_in_network')
    client = mock('client')
    client.expects(:stream).with('/events').multiple_yields(*payloads.map { |p| [p] })
    got = []
    described_class.new(client).each { |e| got << e }

    assert(got.all? { |e| e.is_a?(MKIt::Container::Event) })
    assert_equal %i[container network container container network container container container], got.map(&:kind)
    assert_equal 1, got.map(&:container_id).uniq.size
  end
end
