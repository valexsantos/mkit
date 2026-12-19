# frozen_string_literal: true

require 'mkit/version'
require 'mkit/health'
require 'mkit/readiness'

class MkitController < MKIt::Server
  get '/mkit/version' do
    "MKIt Server version #{MKIt::VERSION}\n"
  end

  # 200 when every daemon loop is ticking, 503 when one is stuck or dead (usable as a check: curl -f)
  get '/mkit/health' do
    health = MKIt::Health.of(MKIt::System)
    status(health.healthy? ? 200 : 503)
    health.to_s
  end

  # 200 when the daemon can do its work, 503 when what it needs is missing (the container runtime)
  get '/mkit/ready' do
    readiness = MKIt::Readiness.of(MKIt::System)
    status(readiness.ready? ? 200 : 503)
    readiness.to_s
  end

  put '/mkit/proxy/restart' do
    MKIt::HAProxy.restart
  end

  put '/mkit/proxy/start' do
    MKIt::HAProxy.start
  end

  put '/mkit/proxy/stop' do
    MKIt::HAProxy.stop
  end

  get '/mkit/proxy/status' do
    MKIt::HAProxy.status
  end
end
