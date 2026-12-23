# frozen_string_literal: true

require 'mkit/app/model/service'
require 'mkit/app/helpers/services_helper'
require 'mkit/app/helpers/params_helper'
require 'mkit/app/helpers/scale_helper'
require 'mkit/app/helpers/hpa_helper'
require 'mkit/app/helpers/migrations_helper'
require 'mkit/pods/container_log_listener'
require 'mkit/pods/container_exec_command'

class ServicesController < MKIt::Server
  helpers MKIt::ServicesHelper
  helpers MKIt::ParamsHelper
  helpers MKIt::ScaleHelper
  helpers MKIt::HpaHelper
  helpers MKIt::MigrationsHelper

  # curl localhost:4567/services
  get '/services' do
    if params[:id]
      redirect "/services/#{params[:id]}"
    elsif params[:name]
      srv = find_by_id_or_name
      format_response(srv)
    else
      services = params[:tag] ? Service.tagged(params[:tag]) : Service.all
      format_response(services)
    end
  end

  get '/services/:id' do
    srv = find_by_id_or_name
    resp = if params[:format] == 'yaml'
             srv.to_h({details: params[:details] == 'true'}).to_yaml(line_width: -1)
           elsif params[:format] == 'json'
             JSON.pretty_generate(srv.to_h({details: params[:details] == 'true'}))
           else
             format_response(srv)
           end
    resp
  end

  get '/services/:id/logs' do
    srv = find_by_id_or_name
    if !websocket?
      srv.log
    else
      pod = find_srv_pod_by_id_or_name(srv)
      options_parameter = build_options_hash(params: params, options: [
        :nr_lines, :pods, :follow, :details, :timestamps, :clear
      ])
      serve_websocket do |ws|
        ws.send("<<<< %s | %s >>>>\n" % [srv.name, pod.name])
        MKIt::ContainerLogListener.new(pod, ws, options: options_parameter)
      end
    end
  end

  # curl -X PUT localhost:4567/services/1  -F "file=@mkit/samples/mkit.yml"
  put '/services/:id' do
    srv = find_by_id_or_name
    if params[:file]
      tempfile = params[:file][:tempfile]
      yaml = YAML.safe_load(tempfile.read)
      srv.update!(yaml)
    end
    # a definition without `tags` removes them: say which
    removed = srv.removed_tags.to_a
    (removed.empty? ? '' : "tags removed: #{removed.join(', ')}\n") + format_response(srv)
  end

  # curl -X PUT 'localhost:4567/services/1/tags?add=a,b&remove=c' (no new version: the pods do not change)
  put '/services/:id/tags' do
    srv = find_by_id_or_name
    srv.retag!(add: params[:add], remove: params[:remove])
    format_response(srv)
  end

  # Removes a pod: gracefully by default (a new pod first, the old one drains), or now with ?graceful=false. Same as
  # DELETE /api/v1/services/:id/pods/:pod_id, with the answers of the text endpoints.
  # curl -X DELETE localhost:4567/services/1/pods/abc123abc123
  delete '/services/:id/pods/:pod_id' do
    srv = find_by_id_or_name
    pod = srv.find_pod_by_id_or_name(params[:pod_id])
    error 404, "Couldn't find Pod '#{params[:pod_id]}'\n" unless pod

    srv.remove_pod(pod, graceful: params[:graceful] != 'false')
    format_response(srv.reload)
  end

  # curl -X DELETE localhost:4567/services/1
  delete '/services/:id' do
    srv = find_by_id_or_name
    MkitJob.publish(topic: :delete_service, service_id: srv.id)
    format_response(srv)
  end

  # curl -X POST localhost:4567/services  -F "file=@mkit/samples/mkit.yml"
  post '/services' do
    srv = 'no file'
    if params[:file]
      tempfile = params[:file][:tempfile]
      yaml = YAML.safe_load(tempfile.read)
      srv = Service.create(yaml)
    end
    format_response(srv)
  end

  post '/services/migrate' do
    srv = 'no file'
    if params[:file]
      tempfile = params[:file][:tempfile]
      yaml = YAML.safe_load(tempfile.read)
      srv = migrate_service(yaml).to_yaml(line_width: -1)
    end
    srv
  end

  #
  # operations
  #
  # curl -X PUT localhost:4567/services/1/start
  put '/services/:id/start' do
    srv = find_by_id_or_name
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    format_response(srv)
  end

  # curl -X PUT localhost:4567/services/1/stop
  put '/services/:id/stop' do
    srv = find_by_id_or_name
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    format_response(srv)
  end

  put '/services/:id/restart' do
    srv = find_by_id_or_name
    MkitJob.publish(topic: :stop_service, service_id: srv.id)
    MkitJob.publish(topic: :start_service, service_id: srv.id)
    format_response(srv)
  end

  # replaces the pods without the definition changing, one at a time (a job, so it takes its turn with the others)
  put '/services/:id/rollout' do
    srv = find_by_id_or_name
    MkitJob.publish(topic: :rollout_service, service_id: srv.id)
    format_response(srv)
  end

  # a new number of pods and/or new bounds, with no new version: ?replicas=3&min_replicas=2&max_replicas=5 (any of them;
  # the number may also come in the path, as older clients send it)
  # curl -X PUT 'localhost:4567/services/1/scale?replicas=3'
  put '/services/:id/scale/?:replicas?' do
    srv = find_by_id_or_name
    publish_scale(srv, replicas: params[:replicas], min_replicas: params[:min_replicas], max_replicas: params[:max_replicas])
    format_response(srv)
  end

  # turns the autoscaler of the service on or off
  put '/services/:id/hpa/:state' do
    srv = find_by_id_or_name
    error 400, "the autoscaler goes on or off\n" unless %w[on off].include?(params[:state])

    params[:state] == 'on' ? srv.enable_hpa! : srv.disable_hpa!
    format_response(srv)
  end

  # what the autoscaler of the service sees and wants
  get '/services/:id/hpa' do
    srv = find_by_id_or_name
    hpa_text(srv, hpa_status_of(srv))
  end

  get '/services/:id/pods/exec' do
    srv = find_by_id_or_name
    raise MKIt::BaseException.new(400, "Bad request") unless websocket?

    pod = find_srv_pod_by_id_or_name(srv)
    options_parameter = build_options_hash(params: params, options: [:varargs, :interactive, :detached, :tty])
    raise MKIt::BaseException.new(400, "Missing parameters") unless options_parameter[:varargs]
    options_parameter[:varargs] = JSON.parse(params['varargs'])
    serve_websocket { |ws| MKIt::ContainerExecCommand.new(pod, ws, options: options_parameter) }
  end
end
