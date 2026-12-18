# frozen_string_literal: true

require 'mkit/app/model/pod'
require 'mkit/app/helpers/pods_helper'
require 'mkit/app/helpers/params_helper'
require 'mkit/pods/container_exec_command'
require 'mkit/exceptions'

class PodsController < MKIt::Server
  helpers MKIt::PodsHelper
  helpers MKIt::ParamsHelper

  get '/pods/:id/exec' do
    pod = find_by_id_or_name
    raise MKIt::BaseException.new(400, "Bad request") unless websocket?

    options_parameter = build_options_hash(params: params, options: [:varargs])
    raise MKIt::BaseException.new(400, "Missing parameters") unless options_parameter[:varargs]
    options_parameter[:varargs] = JSON.parse(params['varargs'])
    serve_websocket { |ws| MKIt::ContainerExecCommand.new(pod, ws, options: options_parameter) }
  end

  post '/services/:service_id/pods' do
    "Not implemented\n"
  end
end
