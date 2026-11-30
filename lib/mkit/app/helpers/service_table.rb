# frozen_string_literal: true

require 'text-table'

module MKIt
  # Text table of services (the `status` output). The pods column shows ready/total and the pod names; with
  # pods: true the pods follow as a list grouped by service, one line per pod.
  class ServiceTable
    HEAD = %w[id name addr ports pods status].freeze
    INDENT = '  '
    UNITS = [[86_400, 'd'], [3600, 'h'], [60, 'm'], [1, 's']].freeze

    def initialize(services, pods: false, now: Time.now)
      @services = services
      @pods = pods
      @now = now
    end

    def to_s
      return services_table unless @pods

      [services_table, pods_list].join("\n")
    end

    private

    def services_table
      table = Text::Table.new
      table.head = HEAD
      @services.each { |srv| table.rows << service_row(srv) }
      table.to_s
    end

    def pods_list
      lines = @services.reject { |srv| srv.pod.empty? }.flat_map do |srv|
        [srv.name.to_s, *aligned(srv.pod.map { |p| pod_fields(p) }).map { |l| INDENT + l }]
      end
      "#{lines.join("\n")}\n"
    end

    def aligned(rows)
      widths = rows.transpose.map { |col| col.map(&:size).max }
      rows.map { |r| r.each_with_index.map { |c, i| c.ljust(widths[i]) }.join('  ').rstrip }
    end

    def service_row(srv)
      [srv.id, srv.name, srv.lease&.ip, ports(srv), pods_summary(srv.pod), srv.status]
    end

    def ports(srv)
      srv.ingress.frontends&.map { |f| f.ssl? ? "#{f.mode}s/#{f.port}" : "#{f.mode}/#{f.port}" }&.join(',')
    end

    def pods_summary(pods)
      ["#{pods.count(&:ready?)}/#{pods.size}", *pods.map { |p| p.name.to_s }].join(' ')
    end

    def pod_fields(pod)
      [pod.name.to_s, pod.phase.to_s, pod.ready? ? 'ready' : 'not-ready', pod.ip || '-',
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
