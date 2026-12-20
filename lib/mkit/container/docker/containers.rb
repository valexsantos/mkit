# frozen_string_literal: true

require 'json'
require 'shellwords'
require 'mkit/container/containers'
require 'mkit/container/errors'
require 'mkit/container/docker/payload'
require 'mkit/container/docker/mapper'
require 'mkit/container/docker/stream_demux'
require 'mkit/container/cpu_stat'
require 'mkit/container/exec_session'
require 'mkit/container/utf8_buffer'

module MKIt
  module Container
    module Docker
      # Container operations through the Docker Engine API.
      class Containers < Container::Containers
        PULL_TIMEOUT = 600

        CGROUP_ROOT = '/sys/fs/cgroup'

        # throttling: :cgroup makes `stats` read the CPU throttling of the container from its cgroup (under cgroup_root),
        # :calculated leaves it out (the runtime API says zero for it on Podman, see Container::CpuStat)
        def initialize(client, mapper: Mapper, throttling: :calculated, cgroup_root: CGROUP_ROOT)
          super()
          @client = client
          @mapper = mapper
          @throttling = throttling
          @cgroup_root = cgroup_root
          @warned = {}
          @warn_lock = Mutex.new
        end

        # Equivalent of `docker run -d`.
        def run(spec)
          id = create(spec)
          start(id)
          id
        end

        def start(id)
          @client.post("/containers/#{id}/start")
        end

        # seconds on top of the time to exit that the call waits for the answer
        STOP_MARGIN = 15

        def stop(id, timeout: nil)
          return @client.post("/containers/#{id}/stop") if timeout.nil?

          @client.post_raw("/containers/#{id}/stop", nil, { t: timeout }, read_timeout: timeout + STOP_MARGIN)
        end

        def remove(id)
          @client.delete("/containers/#{id}", force: true)
        end

        def find(id)
          inspect = inspect_raw(id)
          inspect.nil? ? nil : @mapper.info(inspect)
        end

        # every container, running or not
        def list
          Array(@client.get('/containers/json', all: 1)).map { |payload| @mapper.container_summary(payload) }
        end

        # One reading (`one-shot`): without it the daemon samples for a second to give the CPU of a stream.
        def stats(id)
          payload = @client.get("/containers/#{id}/stats", { stream: false, 'one-shot': true })
          return nil if payload.nil?

          stats = @mapper.stats(payload)
          @throttling == :cgroup ? with_throttling(stats, id) : stats
        end

        # Where the cgroup of the container is. Docker does not say it: it is made from the cgroup driver of the daemon
        # (a scope of system.slice with systemd, a directory of docker with cgroupfs) and the id of the container.
        # Only cgroup v2.
        def cgroup_path(id)
          return nil unless cgroup_v2?

          full_id = inspect_raw(id)&.dig('Id')
          return nil if full_id.nil?

          @cgroup_driver == 'systemd' ? "/system.slice/docker-#{full_id}.scope" : "/docker/#{full_id}"
        end

        def exec(id, cmd)
          exec_id = create_exec(id, exec_config(Shellwords.split(cmd)))
          output = @client.post_raw("/exec/#{exec_id}/start", { 'Detach' => false, 'Tty' => true })
          code = @client.get("/exec/#{exec_id}/json")['ExitCode']
          raise ExecFailed, "exec '#{cmd[0..30]}' exited with #{code}" unless code.to_i.zero?

          output.to_s
        end

        def logs(id, tail: 20)
          body = @client.get_raw("/containers/#{id}/logs", log_query(tail: tail))
          return '' if body.nil?

          tty?(id) ? Container::Utf8Buffer.decode(body) : StreamDemux.decode(body)
        end

        # nil when the log driver has no file (the runtime answers an empty path)
        def log_path(id)
          path = inspect_raw(id)&.dig('LogPath')
          path unless path.to_s.empty?
        end

        def follow_logs(id, **query)
          decoder = tty?(id) ? Container::Utf8Buffer.new : StreamDemux.new
          @client.stream_chunks("/containers/#{id}/logs", log_query(**query)) do |chunk|
            feed_logs(decoder, chunk) { |text| yield text }
          end
          flush_logs(decoder) { |text| yield text }
        end

        def attach_exec(id, cmd, detached: false, tty: true)
          exec_id = create_exec(id, exec_config(cmd, detached: detached, stdin: true, tty: tty))
          stream = @client.hijack("/exec/#{exec_id}/start", 'Detach' => detached, 'Tty' => !detached && tty)
          ExecSession.new(stream, status: -> { @client.get("/exec/#{exec_id}/json") })
        end

        private

        # tty streams are raw bytes, the others are multiplexed frames
        def feed_logs(decoder, chunk)
          if decoder.is_a?(StreamDemux)
            decoder.feed(chunk) { |text| yield text }
          else
            text = decoder.feed(chunk)
            yield text unless text.empty?
          end
        end

        def flush_logs(decoder)
          if decoder.is_a?(StreamDemux)
            decoder.flush { |text| yield text }
          else
            text = decoder.flush
            yield text unless text.empty?
          end
        end

        def with_throttling(stats, id)
          path = cgroup_path(id)
          throttling = path && Container::CpuStat.read(File.join(@cgroup_root, path, 'cpu.stat'))
          return Stats.new(**stats.to_h, **throttling) if throttling

          warn_once(:unreadable, 'collector.throttling is cgroup, but the cgroup of a container could not be read (the daemon ' \
                                 'is not on the host of the runtime, it has no permission, or the host has cgroup v1): ' \
                                 'the CPU throttling is left out')
          stats
        end

        # what the daemon says of its cgroups, asked until it answers and then kept; nothing but v2 with a known driver
        def cgroup_v2?
          @cgroup_driver, @cgroup_version = @client.get('/info').values_at('CgroupDriver', 'CgroupVersion') if @cgroup_driver.nil?
          return false unless %w[systemd cgroupfs].include?(@cgroup_driver)
          return true if @cgroup_version.to_s == '2'

          warn_once(:version, "the CPU throttling is read from cgroup v2, the runtime has v#{@cgroup_version}: it is left out")
          false
        end

        # one line of the log for a thing that would be said at every reading of every pod (the readings run together)
        def warn_once(key, message)
          first = @warn_lock.synchronize { @warned[key] ? false : (@warned[key] = true) }
          MKItLogger.warn(message) if first
        end

        def inspect_raw(id)
          @client.get("/containers/#{id}/json")
        end

        def tty?(id)
          inspect_raw(id)&.dig('Config', 'Tty') == true
        end

        def create(spec)
          created = post_create(spec)
          if created.nil? # 404: image not present locally, like `docker run` we pull it
            pull_image(spec.image)
            created = post_create(spec)
            raise NotFound, "image #{spec.image} not found" if created.nil?
          end
          created['Id']
        end

        def post_create(spec)
          @client.post('/containers/create', Payload.new(spec).to_h, name: spec.name)
        end

        # the daemon answers 404 when the container does not exist
        def create_exec(id, config)
          created = @client.post("/containers/#{id}/exec", config)
          raise NotFound, "container #{id} not found" if created.nil?

          created['Id']
        end

        # Pulls can take minutes and report failures (auth, rate limit) inside the progress stream.
        def pull_image(image)
          from, tag = split_image(image)
          progress = @client.post_raw('/images/create', nil, { fromImage: from, tag: tag }.compact,
                                      read_timeout: PULL_TIMEOUT)
          raise_pull_error(image, progress)
        end

        def raise_pull_error(image, progress)
          progress.to_s.each_line do |line|
            message = pull_error(line)
            raise Error, "could not pull #{image}: #{message}" if message
          end
        end

        def pull_error(line)
          JSON.parse(line)['error']
        rescue JSON::ParserError
          nil
        end

        # "repo:5000/img:1.0" => ["repo:5000/img", "1.0"]; digests stay in fromImage
        def split_image(image)
          return [image, nil] if image.include?('@')

          name, _, tag = image.rpartition(':')
          return [image, 'latest'] if name.empty? || tag.include?('/')

          [name, tag]
        end

        def exec_config(cmd, detached: false, stdin: false, tty: true)
          attach = !detached
          {
            'Cmd' => cmd, 'AttachStdin' => stdin && attach, 'AttachStdout' => attach,
            'AttachStderr' => attach, 'Tty' => attach && tty, 'Detach' => detached
          }
        end

        def log_query(tail: nil, follow: false, timestamps: false, since: nil, until_: nil, details: false)
          { stdout: 1, stderr: 1, tail: tail, follow: follow ? 1 : nil, timestamps: timestamps ? 1 : nil,
            since: since, until: until_, details: details ? 1 : nil }.compact
        end
      end
    end
  end
end
