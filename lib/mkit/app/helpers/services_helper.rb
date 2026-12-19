# frozen_string_literal: true

require 'mkit/app/helpers/service_list'
require 'mkit/readiness'
module MKIt
  module ServicesHelper
    def format_response(data)
      MKIt::ServiceList.new(data.respond_to?(:each) ? data : [data], notice: MKIt::Readiness.current.notice).to_s
    end

    def find_by_id_or_name
      srv = Service.find_by_id(params[:id])
      srv ||= Service.find_by_name(params[:id])
      error 404, "Couldn't find Service '#{params[:id]}'\n" unless srv
      srv
    end

    def find_srv_pod_by_id_or_name(srv)
      if params[:pod_id]
        pod = srv.find_pod_by_id_or_name(params[:pod_id])
      else
        pod = srv.pod.first
      end
      error 404, "Service pod not found." unless pod
      pod
    end
  end
end
