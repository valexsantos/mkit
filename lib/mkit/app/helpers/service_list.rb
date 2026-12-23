# frozen_string_literal: true

require 'mkit/app/helpers/api_presenters'

module MKIt
  # Text output of `mkit ps` / `mkit status`: one aligned line per service (id, name, addr, ports, status and
  # ready/total pods, and its tags when any of the services has them), each followed by one indented line per pod with its state.
  class ServiceList
    HEAD = %w[ID NAME ADDR PORTS STATUS PODS].freeze
    INDENT = '      '
    GAP = '  '
    UNITS = [[86_400, 'd'], [3600, 'h'], [60, 'm'], [1, 's']].freeze

    # notice: a line before the list when what it says may not be so (the runtime is away); the state is then UNKNOWN
    def initialize(services, now: Time.now, notice: nil)
      @services = services
      @now = now
      @notice = notice
    end

    def to_s
      "#{[@notice, *lines].compact.join("\n")}\n"
    end

    private

    # the header, then each service line followed by the lines of its pods
    def lines
      head, *services = aligned([header, *@services.map { |srv| service_fields(srv) }])
      pods = pod_lines
      [head, *@services.zip(services).flat_map { |srv, line| [line, *pods.shift(srv.pod.size)] }]
    end

    def pod_lines
      aligned(@services.flat_map { |srv| srv.pod.map { |p| pod_fields(p) } }).map { |l| INDENT + l }
    end

    # columns padded to the widest cell (the last one is left as it is)
    def aligned(rows)
      widths = rows.transpose.map { |col| col.map(&:size).max }
      rows.map { |r| r.each_with_index.map { |c, i| c.ljust(widths[i]) }.join(GAP).rstrip }
    end

    def service_fields(srv)
      fields = [srv.id.to_s, srv.name.to_s, srv.lease&.ip || '-', ports(srv), service_status(srv), ready_count(srv.pod, srv)]
      tagged? ? fields << (tags_of(srv).join(',').then { |t| t.empty? ? '-' : t }) : fields
    end

    def header
      tagged? ? HEAD + ['TAGS'] : HEAD
    end

    # the column of the tags is there only when a service in the list has tags
    def tagged?
      @tagged = @services.any? { |srv| tags_of(srv).any? } if @tagged.nil?
      @tagged
    end

    def tags_of(srv)
      Array(srv.tags)
    end

    def ports(srv)
      list = srv.ingress&.frontends&.map { |f| f.ssl? ? "#{f.mode}s/#{f.port}" : "#{f.mode}/#{f.port}" }
      list.nil? || list.empty? ? '-' : list.join(',')
    end

    def service_status(srv)
      @notice ? ApiPresenters::UNKNOWN : srv.status.to_s
    end

    # ready/total, and a note for a service that has an autoscaler that is off
    def ready_count(pods, srv = nil)
      count = "#{@notice ? 0 : pods.count(&:ready?)}/#{pods.size}"
      srv&.autoscaled? && !srv.hpa_enabled ? "#{count} (autoscaler off)" : count
    end

    def pod_fields(pod)
      [pod.name.to_s, @notice ? ApiPresenters::UNKNOWN : pod.phase.to_s, !@notice && pod.ready? ? 'ready' : 'not-ready', pod.ip || '-',
       "restarts=#{pod.restart_count}", "age=#{age(pod)}", "up=#{uptime(pod)}", pod_info(pod).to_s]
    end

    def pod_info(pod)
      if pod.creation_error
        "(#{pod.creation_error})"
      elsif pod.next_restart_at && pod.next_restart_at > @now
        "(restart in #{duration(pod.next_restart_at - @now)})"
      end
    end

    # time since the pod was created
    def age(pod)
      pod.created_at ? duration(@now - pod.created_at) : '-'
    end

    # time since the container last started; '-' while it is not running
    def uptime(pod)
      pod.live? && pod.started_at ? duration(@now - pod.started_at) : '-'
    end

    def duration(seconds)
      size, unit = UNITS.find { |s, _| seconds >= s } || UNITS.last
      "#{(seconds / size).floor}#{unit}"
    end
  end
end
