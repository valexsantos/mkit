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
      api_key = request.env['HTTP_X_API_KEY'] || metrics_bearer_token
      unless api_key && !api_key.empty? && MKIt::Config.client_ids.include?(api_key)
        error 401, 'Unauthorized - please add your client-id to authorized clients list'
      end
    end

    # Prometheus sends its credentials as "Authorization: Bearer <token>" (scrape_config authorization): on /metrics, and only
    # there, the token is the client id
    def metrics_bearer_token
      request.path_info == '/metrics' ? request.env['HTTP_AUTHORIZATION'].to_s[/\ABearer (\S+)\z/, 1] : nil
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
