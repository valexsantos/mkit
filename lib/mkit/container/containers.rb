# frozen_string_literal: true

require 'mkit/container/abstract'
require 'mkit/container/models'

module MKIt
  module Container
    # Contract for container lifecycle operations.
    class Containers
      extend Abstract

      # stop(id, timeout: nil): asks the container to exit and kills it after `timeout` seconds (nil: the runtime's own
      #                         time); returns when it has exited
      # run(spec): creates (pulling the image if needed) and starts a container, returns its id
      # find(id): Container::Info, nil when the container does not exist
      # inspect_raw(id): the JSON the runtime says of the container, as it says it (Hash), nil when it does not exist
      # list: [Container::ContainerSummary], every container of the runtime, running or not
      # exec(id, cmd): runs cmd inside the container and returns its output (raises ExecFailed)
      # logs(id, tail:): last log lines as text
      # log_path(id): log file in the host, nil when the log driver has none
      # follow_logs(id, **query) { |text| }: streams log text as it is produced
      # attach_exec(id, cmd, detached:, tty:): starts an interactive exec, returns a bidirectional IO that also answers
      #   exit_code (Container::ExecSession). Without a tty the stream is multiplexed: stdout and stderr apart (StreamDemux)
      # stats(id): Container::Stats of the container now, nil when the container does not exist
      abstract_methods :run, :start, :stop, :remove, :find, :inspect_raw, :list, :exec, :logs, :log_path,
                       :follow_logs, :attach_exec, :stats
    end
  end
end
