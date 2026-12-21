# frozen_string_literal: true

require 'mkit/exceptions'
require 'mkit/app/helpers/web_socket_helper'

module MKIt
  class Server < Sinatra::Base
    set :default_content_type, :json
    set :dump_errors, true
    set :show_exceptions, false
    set :raise_errors, false
    set :sockets, []
    set :listeners, []
    helpers MKIt::WebSocketHelper

    before do
      # GET /metrics is open: Prometheus reads it as it is, it has no key to send (docs/metrics.md)
      next if request.path_info == '/metrics'

      api_key = request.env['HTTP_X_API_KEY']
      unless api_key && !api_key.empty? && MKIt::Config.client_ids.include?(api_key)
        error 401, 'Unauthorized - please add your client-id to authorized clients list'
      end
    end

    error MKIt::BaseException do |e|
      MKItLogger.debug e
      error e.error_code, e.message
    end

    error do |e|
      MKItLogger.debug e
      error 500, "Internal server error: #{e.message}"
    end
  end
end
