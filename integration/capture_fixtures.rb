# frozen_string_literal: true

# Records what a real daemon answers (container inspect, events, log frames) as the fixtures the unit specs read
# (spec/fixtures/<runtime>/api-<version>/). MKIT_RUNTIME (docker, the default, or podman) and MKIT_SOCKET select the
# daemon. Run it with `make capture-fixtures` (Docker) or by hand on the host of Podman, never from the normal runs:
# the output is only worth committing when the daemon version changes (the diff shows what it changed).
require 'support'
require 'mkit/container/http/unix_client'
require 'json'
require 'base64'
require 'fileutils'
require 'timeout'

module Capture
  Resource = Struct.new(:cpu_limits, :memory_limits, :memory_swap_limits)

  # Makes two captures of the same thing equal: ids, names, times and mac addresses are replaced by stable values.
  class Normalizer
    ID = /\b[0-9a-f]{64}\b/
    SHORT_ID = /\b[0-9a-f]{12}\b/
    TIME = /\b[1-9]\d{3}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z/
    MAC = /\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b/
    IPV4 = /\b(?:\d{1,3}\.){3}\d{1,3}\b/
    UNIX_TIME = /"Created":\d{9,}/ # the creation time of a container, in seconds

    def initialize
      @ids = {}
      @ips = {}
      @names = {}
    end

    def name(real, fake)
      @names[real] = fake
    end

    # every full id and every address of the text gets its stable value, by order of appearance (a short id is the
    # prefix of a full one; the address a container is given depends on what was running before)
    def learn(object)
      text = JSON.generate(object)
      text.scan(ID).each { |id| @ids[id] ||= format('%064x', @ids.size + 1) }
      text.scan(IPV4).each { |ip| @ips[ip] ||= "10.0.0.#{@ips.size + 1}" }
    end

    def call(object)
      text = JSON.generate(object)
      @ids.each { |real, fake| text = text.gsub(real, fake).gsub(real[0, 12], fake[0, 12]) }
      @names.each { |real, fake| text = text.gsub(real, fake) }
      text = text.gsub(TIME, '2026-01-01T00:00:00.000000000Z').gsub(MAC, '02:42:ac:11:00:02')
      text = text.gsub(IPV4) { |ip| @ips.fetch(ip, ip) }.gsub(UNIX_TIME, '"Created":1767225600')
      JSON.parse(text.gsub(/"Pid":[1-9]\d*/, '"Pid":4242'))
    end
  end

  # Runs the scenarios and keeps what the daemon said about them.
  class Scenarios
    include Integration::Helpers

    attr_reader :inspects, :events, :logs, :listings

    def initialize
      @client = MKIt::Container::Http::UnixClient.new(socket: Integration.socket || abort('set MKIT_SOCKET'))
      @inspects = {}
      @events = {}
      @logs = {}
      @listings = {}
      @names = {}
    end

    def run
      listen { |stream| scenarios(stream) }
      self
    ensure
      cleanup
    end

    # used by Helpers#eventually, which is written for the specs
    def flunk(message)
      raise message
    end

    def api_version
      @client.get('/version')['ApiVersion']
    end

    def runtime_version
      @client.get('/version')['Version']
    end

    # real name => stable name, for the normalizer
    attr_reader :names

    private

    def listen
      stream = Queue.new
      thread = Thread.new { @client.stream('/events') { |payload| stream << payload } }
      sleep 1
      yield stream
    ensure
      thread&.kill
    end

    def scenarios(stream)
      list_everything
      network_lifecycle(stream)
      default_network
      exited(stream)
      oom(stream)
      start_failed(stream)
      tty(stream)
      address_at_start_event(stream)
      exec_events(stream)
      image_pull(stream)
      multiplexed_logs
    end

    # what the daemon lists: first, with only alpine around (no other container, no other image), one container using
    # a named volume. The host name and the daemon id are replaced.
    def list_everything
      purge_leftovers
      @client.delete('/images/busybox:1.36')
      @client.post_raw('/images/create', nil, { fromImage: 'alpine', tag: '3.20' })
      vol = unique(:volumes)
      named('data-1', vol)
      volumes.create(vol)
      real = unique(:containers)
      named('web-0', real)
      start_container(name: real, binds: [Integration::FakeVolume.new(vol, '/data')])
      @listings['containers'] = @client.get('/containers/json', all: 1)
      @listings['images'] = @client.get('/images/json')
      @listings['volumes'] = @client.get('/volumes')
      @listings['volumes_usage'] = @client.get('/system/df', type: 'volume')
      @listings['system_info'] = @client.get('/info').merge('Name' => "#{Integration.runtime}-host", 'ID' => 'AAAA:BBBB:CCCC')
      @listings['system_df'] = @client.get('/system/df')
      @listings['version'] = @client.get('/version')
    end

    # a container created with a tty (the spec of mkit never asks for one: the daemon is asked directly)
    def tty(_stream)
      real = unique(:containers)
      named('web-5', real)
      @client.post('/containers/create', { 'Image' => Integration::IMAGE, 'Tty' => true, 'Cmd' => ['sleep', '60'] },
                   name: real)
      @client.post("/containers/#{real}/start")
      @inspects['tty_running'] = inspect_of(real)
    end

    # what the daemon says about the container at the moment its start event is read (is the address there yet?)
    def address_at_start_event(stream)
      net = unique(:networks)
      named('mkit-net', net)
      networks.create(net)
      real = unique(:containers)
      named('web-7', real)
      id = start_container(name: real, network: net)
      Timeout.timeout(15) do
        loop do
          event = stream.pop
          break if event['Type'] == 'container' && event['Action'] == 'start' && event.dig('Actor', 'ID') == id
        end
      end
      @inspects['at_start_event'] = inspect_of(id)
    end

    def exec_events(stream)
      real = unique(:containers)
      named('web-6', real)
      id = start_container(name: real)
      containers.exec(id, 'ls -l /')
      @events['exec'] = events_of(stream, id)
    end

    # image events: the image is removed first, so that it is really pulled
    def image_pull(stream)
      @client.delete('/images/busybox:1.36')
      events_of(stream, nil, wait: 0.5)
      @client.post_raw('/images/create', nil, { fromImage: 'busybox', tag: '1.36' })
      @events['image_pull'] = events_of(stream, nil, wait: 1.5, type: 'image')
    end

    def inspect_of(id)
      @client.get("/containers/#{id}/json")
    end

    # events of one container (and the network events that name it), since the last call
    # type: all the events of that type instead (the ones that are not about a container)
    def events_of(stream, id, wait: 1.5, type: nil)
      sleep wait
      all = []
      all << stream.pop until stream.empty?
      return all.select { |e| e['Type'] == type } if type

      all.select { |e| e.dig('Actor', 'ID') == id || e.dig('Actor', 'Attributes', 'container') == id }
    end

    # what an earlier run left behind (a crash): only what this tool names, never anything else of the daemon
    def purge_leftovers
      containers.list.select { |c| c.name.start_with?('mkit-it-') }.each { |c| containers.remove(c.id) }
      volumes.list.select { |v| v.name.start_with?('mkit-it-') }.each { |v| volumes.remove(v.name) }
    end

    def cleanup
      created[:containers].each { |n| safely { containers.remove(n) } }
      created[:networks].each { |n| safely { networks.remove(n) } }
      created[:volumes].each { |n| safely { volumes.remove(n) } }
    end

    def named(fake, real)
      @names[real] = fake
    end

    def network_lifecycle(stream)
      net = unique(:networks)
      named('mkit-net', net)
      networks.create(net)
      real = unique(:containers)
      named('web-1', real)
      id = start_container(name: real, network: net)
      @inspects['running_in_network'] = inspect_of(id)
      containers.stop(id)
      @inspects['stopped_in_network'] = inspect_of(id)
      containers.remove(id)
      @events['lifecycle_in_network'] = events_of(stream, id)
    end

    # the network every container is in when the service asks for `bridge` (Podman names it differently inside the
    # container and in the list of networks)
    def default_network
      real = unique(:containers)
      named('web-8', real)
      id = start_container(name: real, network: 'bridge')
      @inspects['in_default_network'] = inspect_of(id)
      @listings['container_stats'] = @client.get("/containers/#{id}/stats", stream: false, 'one-shot': true)
      @listings['networks'] = @client.get('/networks')
    end

    def exited(stream)
      real = unique(:containers)
      named('web-2', real)
      id = start_container(name: real, command: 'sh -c "exit 7"')
      eventually { inspect_of(id).dig('State', 'Status') == 'exited' }
      @inspects['exited_with_error'] = inspect_of(id)
      @events['exited_with_error'] = events_of(stream, id)
    end

    def oom(stream)
      real = unique(:containers)
      named('web-3', real)
      id = containers.run(oom_spec(real))
      eventually { inspect_of(id).dig('State', 'Status') == 'exited' }
      @inspects['oom_killed'] = inspect_of(id)
      @events['oom_killed'] = events_of(stream, id)
    end

    def oom_spec(name)
      service = Integration::FakeService.new(image: Integration::IMAGE, command: 'tail /dev/zero', service_config: [],
                                             volume: [], resource: Resource.new(nil, '16m', '16m'))
      MKIt::Container::Spec.new(name: name, service: service)
    end

    # the daemon creates the container and then fails to start it: the reason is in State.Error
    def start_failed(stream)
      real = unique(:containers)
      named('web-4', real)
      begin
        start_container(name: real, command: '/nope/not-a-command')
      rescue MKIt::Container::Error
        nil
      end
      inspect = inspect_of(real)
      @inspects['start_failed'] = inspect
      @events['start_failed'] = events_of(stream, inspect['Id'])
    end

    # one second between the two: written together, the daemon reads the two streams in no fixed order
    def multiplexed_logs
      id = start_container(name: unique(:containers), command: %q(sh -c 'echo to-stdout; sleep 1; echo to-stderr >&2'))
      eventually { inspect_of(id).dig('State', 'Status') == 'exited' }
      body = @client.get_raw("/containers/#{id}/logs", stdout: 1, stderr: 1)
      @logs['multiplexed'] = { 'base64' => Base64.strict_encode64(body), 'stdout' => 'to-stdout', 'stderr' => 'to-stderr' }
    end
  end

  def self.write(dir, name, data)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, name), "#{JSON.pretty_generate(data)}\n")
  end

  def self.sequence_times(events)
    events.each_with_index.map { |e, i| e.merge('time' => 1_767_225_600 + i, 'timeNano' => (1_767_225_600 + i) * 1_000_000_000) }
  end

  def self.main
    scenarios = Scenarios.new.run
    normalizer = Normalizer.new
    scenarios.names.each { |real, fake| normalizer.name(real, fake) }
    [scenarios.inspects, scenarios.events, scenarios.listings].each { |group| group.each_value { |v| normalizer.learn(v) } }

    dir = File.expand_path("../spec/fixtures/#{Integration.runtime}/api-#{scenarios.api_version}", __dir__)
    scenarios.inspects.each { |name, v| write(dir, "inspect_#{name}.json", normalizer.call(v)) }
    scenarios.events.each { |name, v| write(dir, "events_#{name}.json", normalizer.call(sequence_times(v))) }
    scenarios.listings.each { |name, v| write(dir, "list_#{name}.json", normalizer.call(v)) }
    scenarios.logs.each { |name, v| write(dir, "logs_#{name}.json", v) }
    write(dir, 'VERSION.json', Integration.runtime => scenarios.runtime_version, 'api' => scenarios.api_version)
    puts "fixtures of #{Integration.runtime} #{scenarios.runtime_version} (API #{scenarios.api_version}) written to #{dir}"
  end
end

Capture.main
