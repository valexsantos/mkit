# frozen_string_literal: true

module MKIt
  module Container
    # Whether the kernel killed a container for passing its memory limit. The runtime does not always say it (Podman
    # answers OOMKilled=false and sends no event for it, and the cgroup is gone with the container), but the kernel
    # does, in its log: `oom-kill:constraint=CONSTRAINT_MEMCG,...,oom_memcg=/machine.slice/libpod-<id>.scope,...`, with
    # the id of the container (docker-<id>.scope for Docker). It needs the permission to read /dev/kmsg (mkitd runs as
    # root); without it, or on a system with no such log, it does not know, and says no.
    class KernelOom
      LOG = '/dev/kmsg'
      CHUNK = 8192
      LOST = 100 # a log read while it is written to may say records were lost: it goes on, this many times

      # path: the kernel log (a file of lines will do, for the specs)
      def initialize(path: LOG)
        @path = path
      end

      def killed?(container_id)
        id = container_id.to_s
        return false if id.empty?

        lines.any? { |line| line.include?('oom-kill:') && line.include?(id) }
      rescue SystemCallError, IOError
        false
      end

      private

      def lines
        File.open(@path, File::RDONLY | File::NONBLOCK) { |file| read_all(file) }.lines
      end

      # /dev/kmsg gives one record for each read, and EAGAIN when it has no more; a file gives it all
      def read_all(file)
        text = +''
        lost = 0
        while (chunk = chunk_of(file))
          chunk.empty? ? lost += 1 : text << chunk
          break if lost > LOST
        end
        text
      end

      # nil when there is no more, an empty text when records were overwritten before they were read
      def chunk_of(file)
        file.read_nonblock(CHUNK)
      rescue IO::WaitReadable, EOFError
        nil
      rescue Errno::EPIPE
        ''
      end
    end
  end
end
