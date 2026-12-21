# frozen_string_literal: true

require 'mkit/app/model/resource'

module MKIt
  # What the two controllers (the text one the client calls, and /api/v1) share to scale a service: the request is
  # worked out and checked against the service before the job is published, so a bad one is a 400 and nothing is queued.
  module ScaleHelper
    # args: replicas, min_replicas and max_replicas, as they came (text or numbers, nil or empty when not given)
    def publish_scale(srv, args)
      request = Resource.scale_request(**args)
      srv.check_scale(request)
      MkitJob.publish(topic: :scale_service, service_id: srv.id, data: request)
    end
  end
end
