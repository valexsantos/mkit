# frozen_string_literal: true

require 'mkit/ctypes'

module MKIt
  # Which service of mkit owns what the runtime lists (images, volumes, containers). The owner comes from the models
  # (the image of the service, its docker volumes, the names of its pods).
  class UsedBy
    def initialize(services)
      @services = services.to_a
    end

    # tags: the "repo:tag" names of an image; services that use one of them
    def image(tags)
      wanted = Array(tags).map { |tag| tagged(tag) }
      owners(@services.select { |srv| wanted.include?(tagged(srv.image)) })
    end

    # services that mount the named docker volume
    def volume(name)
      docker = MKIt::CType::DOCKER_STORAGE.to_s
      owners(@services.select { |srv| srv.volume.any? { |v| v.ctype == docker && v.name == name } })
    end

    # services whose pods run in the network (every service has one, "mkit" unless it asks for another)
    def network(name)
      owners(@services.select { |srv| srv.pods_network == name })
    end

    # the pod of that name and its service, nil when the container is not a pod of mkit
    def container(name)
      srv = @services.find { |s| s.pod.any? { |p| p.name == name } }
      srv && owner(srv).merge('pod' => name)
    end

    private

    def owners(services)
      services.map { |srv| owner(srv) }
    end

    def owner(srv)
      { 'service_id' => srv.id, 'service_name' => srv.name }
    end

    # "nginx" is "nginx:latest"; the colon of a registry port ("repo:5000/app") is not a tag
    def tagged(ref)
      ref = ref.to_s
      last = ref.rpartition(':').last
      ref.include?(':') && !last.include?('/') ? ref : "#{ref}:latest"
    end
  end
end
