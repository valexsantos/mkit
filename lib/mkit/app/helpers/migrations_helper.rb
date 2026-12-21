# frozen_string_literal: true

module MKIt
  module MigrationsHelper

    # `mkit migrate`: the definition in the form of this version. What is already in it stays as it is.
    def migrate_service(yaml)
      service = yaml['service']
      migrate_ports(service)
      migrate_resources(service['resources'])
      migrate_volumes(service)
      service.delete('restart') # never read: the supervisor restarts the pods
      yaml
    end

    # the old `ports`, which became the `ingress`
    def migrate_ports(service)
      ports = service.delete('ports')
      service['ingress'] ||= ports_to_ingress(ports) if ports
    end

    # the memory is `256Mi` (an `m` was MiB) and is the total, with no swap of its own
    def migrate_resources(resources)
      return unless resources.is_a?(Hash)

      resources['limits']&.delete('memory_swap')
      %w[limits requests].each do |section|
        resources[section]&.each { |name, value| resources[section][name] = value.sub(/\A(\d+)m\z/, '\\1Mi') if name == 'memory' }
      end
    end

    # a managed volume is `volume://` (`docker://` was its name)
    def migrate_volumes(service)
      service['volumes'] = service['volumes'].map { |volume| volume.sub(%r{\Adocker://}, 'volume://') } if service['volumes']
    end

    def ports_to_ingress(ports)
      ingress = { frontend: [], backend: [] }

      ports.each_with_index do |port_config, index|
        match = port_config.match(/^(.*?):(.*?):(tcp|http):(.*?)($|:ssl$|:ssl,(.+))$/)
        next unless match

        external_port, internal_port, mode, load_bal, ssl, cert = match.captures

        frontend = {
          name: "frontend-#{external_port}",
          options: [],
          bind: {
            port: external_port,
            mode: mode
          },
          default_backend: "backend-#{external_port}"
        }

        if ssl.start_with?(':ssl')
          frontend[:bind][:ssl] = true
          frontend[:bind][:cert] = cert
        end

        backend = {
          name: "backend-#{external_port}",
          bind: {
            port: internal_port,
            mode: mode
          },
          balance: load_bal
        }

        if mode == 'http'
          a= [
            'option httpclose',
            'option forwardfor',
            'cookie JSESSIONID prefix'
          ]
          backend[:options] = a
          backend[:bind][:options] = [ 'cookie A check' ]
        end
        ingress[:frontend] << frontend
        ingress[:backend] << backend
      end

      ingress.remove_symbols_from_keys
    end

  end
end
