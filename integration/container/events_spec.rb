# frozen_string_literal: true

require 'support'

describe 'Container::Events (real daemon)' do
  # collects the events of the stream in a thread, until the test ends
  def listen
    events = Queue.new
    thread = Thread.new { api.events.each { |e| events << e } }
    yield events
  ensure
    thread&.kill
  end

  # the stream only brings what happens after it is open: provoke events until the first one arrives
  def wait_for_stream(events)
    eventually(message: 'the event stream did not start') do
      start_container(command: 'true')
      sleep 0.3
      !events.empty?
    end
  end

  def drain(events)
    out = []
    out << events.pop until events.empty?
    out
  end

  it 'reports create, start, die and destroy of a container, in this order' do
    listen do |events|
      wait_for_stream(events)
      name = unique(:containers)
      id = start_container(name: name)
      containers.stop(id)
      containers.remove(id)
      actions = []
      eventually(message: "no destroy event, got #{actions}") do
        actions.concat(drain(events).select { |e| e.kind == :container && e.container_name == name }.map(&:action))
        actions.include?(:destroy)
      end

      assert_equal %i[create start die destroy], actions.reject { |a| %i[kill stop init cleanup].include?(a) }
    end
  end

  it 'carries the exit code of the die event' do
    listen do |events|
      wait_for_stream(events)
      name = unique(:containers)
      start_container(name: name, command: 'sh -c "exit 7"')
      die = nil
      eventually(message: 'no die event') do
        die = drain(events).find { |e| e.kind == :container && e.action == :die && e.container_name == name }
      end

      assert_equal 7, die.exit_code
    end
  end

  it 'reports the network events with the container involved' do
    skip 'Podman sends no network events' if Integration.runtime == 'podman'

    listen do |events|
      wait_for_stream(events)
      net = unique(:networks)
      networks.create(net)
      id = start_container
      networks.attach(net, id)
      connect = nil
      eventually(message: 'no connect event') do
        connect = drain(events).find { |e| e.kind == :network && e.action == :connect && e.container_id == id }
      end

      assert connect
    end
  end

  # What Pod#sync_ip relies on: when the start event arrives, the container is already in its network.
  describe 'start of a container that runs in a network' do
    ATTEMPTS = 5

    # inspects the container the instant its start event is read, before anything else can happen
    def ip_at_start(net, name)
      seen = Queue.new
      thread = Thread.new do
        api.events.each do |e|
          next unless e.kind == :container && e.action == :start && e.container_name == name

          seen << containers.find(e.container_id)&.ip_on(net)
        end
      end
      yield
      eventually(message: 'no start event') { !seen.empty? }
      seen.pop
    ensure
      thread&.kill
    end

    it 'already has the ip of the network when the start event is read' do
      net = unique(:networks)
      networks.create(net)
      ips = Array.new(ATTEMPTS) do
        name = unique(:containers)
        ip_at_start(net, name) do
          sleep 0.5 # the stream is open
          start_container(name: name, network: net)
        end
      end

      assert_equal [], ips.each_index.select { |i| ips[i].nil? }, 'attempts whose start event came before the ip'
    end

    it 'connects the network before the container starts' do
      skip 'Podman sends no network events: the address is there at the start (see above)' if Integration.runtime == 'podman'

      listen do |events|
        wait_for_stream(events)
        net = unique(:networks)
        networks.create(net)
        name = unique(:containers)
        id = start_container(name: name, network: net)
        order = []
        eventually(message: "events seen: #{order}") do
          order.concat(drain(events).filter_map { |e| mine(e, id, name) })
          order.include?('container start') && order.include?('network connect')
        end

        assert_operator order.index('network connect'), :<, order.index('container start'), order.inspect
      end
    end

    def mine(event, id, name)
      return "container #{event.action}" if event.kind == :container && event.container_name == name
      return "network #{event.action}" if event.kind == :network && event.container_id == id

      nil
    end
  end
end
