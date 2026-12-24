# frozen_string_literal: true

require 'spec_helper'
require 'mkit/collector'
require 'rack/test'
require 'sinatra/base'
require 'json'
require 'yaml'
require 'tempfile'
require 'time'
require 'support/logger'
require 'mkit/config/config'
require 'mkit/container/models'

# the models need the whole application: stand-ins with the used interface are enough here
class Service; end unless defined?(Service)
class MkitJob; end unless defined?(MkitJob)
MKIt::System = {} unless MKIt.const_defined?(:System)

require 'mkit/app/model/resource'
require 'mkit/app/controllers/api_controller'

describe ApiController do
  include Rack::Test::Methods

  KEY = 'test-key'
  Frontend = Struct.new(:mode, :port, :ssl) { def ssl? = ssl } unless defined?(Frontend)
  ApiPod = Struct.new(:name, :phase, :ready, :restart_count, :ip, :created_at, :started_at, :live, :next_restart_at,
                      :creation_error, :crash_count, :pod_id, :time_to_ready) do
    def restart_loop? = false
    def kill! = nil
    def ready? = ready
    def live? = live
  end
  ApiVolume = Struct.new(:name, :ctype)
  ApiService = Struct.new(:id, :name, :lease, :ingress, :pod, :status, :image, :volume, :pods_network, :min_replicas,
                          :resource, :tags, :restart_reasons) do
    def replicas = min_replicas

    def max_replicas = min_replicas

    def check_scale(_request) = nil

    def autoscaled? = false

    def hpa_status(utilization:) = { 'configured' => true, 'enabled' => true, 'utilization' => utilization && (utilization * 100) }

    def enable_hpa! = nil

    def disable_hpa! = nil

    def removed_tags = []

    def retag!(add: nil, remove: nil) = tags.replace(((tags - Array(remove)) + Array(add)).uniq)
  end
  ApiResource = Struct.new(:memory_limits, :max_replicas)
  Lease = Struct.new(:ip) unless defined?(Lease)
  Ingress = Struct.new(:frontends) unless defined?(Ingress)

  def app
    ApiController
  end

  def self.config_file
    @config_file ||= Tempfile.new(['mkit', '.yml']).tap do |f|
      f.write({ 'mkit' => { 'clients' => [{ 'id' => KEY }] } }.to_yaml)
      f.flush
    end
  end

  def pod(name = 'web-1')
    ApiPod.new(name, 'RUNNING', true, 0, '10.0.0.5', Time.now - 60, Time.now - 30, true, nil, nil, 0)
  end

  def service(id: 1, name: 'web', image: 'nginx:1.25', pods: [pod], volumes: [], network: 'mkit', tags: [])
    ApiService.new(id, name, Lease.new('10.0.0.2'), Ingress.new([Frontend.new('http', 80, false)]), pods, 'RUNNING',
                   image, volumes, network, 1, nil, tags, {})
  end

  def authorized
    header 'X-API-KEY', KEY
  end

  def body
    JSON.parse(last_response.body)
  end

  before do
    MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
    ApiController.set :runtime_cache, MKIt::TtlCache.new(ttl: 60)
    MKIt::Readiness.stubs(:current).returns(stub(ready?: true, notice: nil, to_h: { 'ready' => true, 'waiting' => 0, 'checks' => [] }))
    @services = [service]
    Service.stubs(:all).returns(@services)
    Service.stubs(:find_by_id).returns(nil)
    Service.stubs(:find_by_name).returns(nil)
  end

  describe 'authentication' do
    it 'answers 401 in JSON without the key' do
      get '/api/v1/services'

      assert_equal 401, last_response.status
      assert_match(%r{application/json}, last_response.content_type)
      assert_equal 401, body['error']['code']
      assert_match(/Unauthorized/, body['error']['message'])
    end

    it 'answers 401 for a key that is not a client' do
      header 'X-API-KEY', 'someone-else'
      get '/api/v1/overview'

      assert_equal 401, last_response.status
    end

    it 'accepts a client given by the environment and refuses the ones of the file it replaces' do
      MKIt::Config.load_yml!(self.class.config_file.path, env: { 'MKIT_CLIENTS' => 'from-env' })
      header 'X-API-KEY', 'from-env'
      get '/api/v1/services'
      assert_equal 200, last_response.status

      header 'X-API-KEY', KEY
      get '/api/v1/services'
      assert_equal 401, last_response.status
    ensure
      MKIt::Config.load_yml!(self.class.config_file.path, env: {})
    end

    it 'answers 401 with no key even when the file has a client with an empty id' do
      file = Tempfile.new(['mkit', '.yml'])
      file.write({ 'mkit' => { 'clients' => [{ 'id' => nil }] } }.to_yaml)
      file.flush
      MKIt::Config.stubs(:config_file).returns(file.path)
      get '/api/v1/overview'

      assert_equal 401, last_response.status
    end

    it 'keeps the text of the 401 for the paths that are not the api' do
      get '/services'

      assert_equal 401, last_response.status
      refute_match(/"error"/, last_response.body)
    end
  end

  describe 'services' do
    it 'lists the services with their pods' do
      authorized
      get '/api/v1/services'

      assert_equal 200, last_response.status
      assert_equal ['web'], body.map { |s| s['name'] }
      assert_equal [1, 1], body.first.values_at('pods_ready', 'pods_total')
      assert_equal 'web-1', body.first['pods'].first['name']
    end

    it 'says the autoscaler of a service that has one, and none for the others' do
      collector = stub('collector')
      collector.expects(:utilization).with('web', has_key(:ready_since)).returns(0.5)
      MKIt::System.stubs(:[]).with(:collector).returns(collector)
      @services.first.stubs(:autoscaled?).returns(true)
      authorized
      get '/api/v1/services'

      assert_equal [true, 50.0], body.first['hpa'].values_at('enabled', 'utilization')
    end

    it 'has no autoscaler for a service without the block' do
      Service.stubs(:find_by_id).with('1').returns(@services.first)
      authorized
      get '/api/v1/services/1'

      assert_equal 200, last_response.status
      assert body.key?('hpa')
      assert_nil body['hpa']
    end

    it 'is an empty list without services' do
      Service.stubs(:all).returns([])
      authorized
      get '/api/v1/services'

      assert_equal [], body
    end

    it 'gets one by id' do
      Service.stubs(:find_by_id).with('1').returns(@services.first)
      authorized
      get '/api/v1/services/1'

      assert_equal 200, last_response.status
      assert_equal 'web', body['name']
    end

    it 'gets one by name' do
      Service.stubs(:find_by_name).with('web').returns(@services.first)
      authorized
      get '/api/v1/services/web'

      assert_equal 1, body['id']
    end

    it 'answers 404 in JSON for a service that does not exist' do
      authorized
      get '/api/v1/services/nope'

      assert_equal 404, last_response.status
      assert_equal "Couldn't find Service 'nope'", body['error']['message']
    end
  end

  describe 'what the container runtime lists' do
    let(:api) { stub('api', containers: containers, images: images, volumes: volumes, system: system, networks: networks) }
    let(:networks) { stub('networks') }
    let(:containers) { stub('containers') }
    let(:images) { stub('images') }
    let(:volumes) { stub('volumes') }
    let(:system) { stub('system') }

    before { MKIt::Container::Registry.stubs(:api).returns(api) }

    it 'lists the containers with the pod that owns each one' do
      containers.stubs(:list).returns([
        MKIt::Container::ContainerSummary.new(id: 'a', name: 'web-1', image: 'nginx:1.25', state: 'running', status: 'Up',
                                              created_at: Time.now),
        MKIt::Container::ContainerSummary.new(id: 'b', name: 'other', image: 'redis', state: 'exited', status: 'Exited',
                                              created_at: Time.now)
      ])
      authorized
      get '/api/v1/containers'

      by_name = body.to_h { |c| [c['name'], c['used_by']] }

      assert_equal({ 'service_id' => 1, 'service_name' => 'web', 'pod' => 'web-1' }, by_name['web-1'])
      assert_nil by_name['other']
    end

    # the runtime does not keep an order from one call to the next, and the page asks again every few seconds
    it 'lists the containers by name, whatever the order the runtime answers in' do
      names = %w[web-2 Alpha ext-httpbin web-1]
      containers.stubs(:list).returns(names.map do |n|
        MKIt::Container::ContainerSummary.new(id: n, name: n, image: 'i', state: 'running', status: 'Up', created_at: Time.now)
      end)
      authorized
      get '/api/v1/containers'

      assert_equal %w[Alpha ext-httpbin web-1 web-2], body.map { |c| c['name'] }
    end

    it 'lists the networks of the runtime first, then the others, each by name, whatever the order the runtime answers in' do
      networks.stubs(:list).returns(%w[rabbitmq none Mkit host bridge compose].map do |n|
        MKIt::Container::NetworkInfo.new(id: n, name: n, driver: 'bridge', scope: 'local', internal: false, subnets: [],
                                         created_at: Time.now, containers: nil)
      end)
      authorized
      get '/api/v1/networks'

      assert_equal %w[bridge host none compose Mkit rabbitmq], body.map { |n| n['name'] }
    end

    it 'lists the images with the services that use them (nginx matches nginx:latest)' do
      @services << service(id: 2, name: 'proxy', image: 'nginx')
      images.stubs(:list).returns([
        MKIt::Container::Image.new(id: 'i1', tags: ['nginx:1.25'], bytes: 10, shared_size: nil, containers: 1, created_at: Time.now),
        MKIt::Container::Image.new(id: 'i2', tags: ['nginx:latest'], bytes: 10, shared_size: nil, containers: 1, created_at: Time.now)
      ])
      authorized
      get '/api/v1/images'

      assert_equal [[1], [2]], body.map { |i| i['used_by'].map { |o| o['service_id'] } }
    end

    it 'lists the volumes with the services that mount them' do
      @services << service(id: 2, name: 'db', volumes: [ApiVolume.new('data', 'docker')])
      volumes.stubs(:list).returns([
        MKIt::Container::VolumeInfo.new(name: 'data', driver: 'local', mountpoint: '/v', bytes: 1, ref_count: 1, created_at: Time.now),
        MKIt::Container::VolumeInfo.new(name: 'lost', driver: 'local', mountpoint: '/w', bytes: 0, ref_count: 0, created_at: Time.now)
      ])
      authorized
      get '/api/v1/volumes'

      assert_equal [[2], []], body.map { |v| v['used_by'].map { |o| o['service_id'] } }
    end

    # any container of the runtime, a pod of mkit or not: mkit reacts to a pod that is gone like to any other crash
    describe 'networks' do
      def network(name, containers: nil)
        MKIt::Container::NetworkInfo.new(id: "id-#{name}", name: name, driver: 'bridge', scope: 'local', internal: false,
                                         subnets: [{ 'subnet' => '172.19.0.0/16', 'gateway' => '172.19.0.1' }],
                                         created_at: Time.now, containers: containers)
      end

      before do
        networks.stubs(:list).returns([network('bridge'), network('mkit'), network('compose_default')])
        networks.stubs(:detail).with('mkit').returns(network('mkit', containers: [{ 'name' => 'web-1', 'ip' => '172.19.0.2' },
                                                                                  { 'name' => 'ext-httpbin', 'ip' => '172.19.0.3' }]))
        networks.stubs(:detail).with('compose_default').returns(network('compose_default', containers: []))
        networks.stubs(:detail).with('gone').returns(nil)
        authorized
      end

      it 'lists them with the services that run in each, without the containers' do
        get '/api/v1/networks'

        assert_equal %w[bridge compose_default mkit], body.map { |n| n['name'] }
        assert_equal [[], [], [1]], body.map { |n| n['used_by'].map { |o| o['service_id'] } }
        assert_equal [true, false, false], body.map { |n| n['predefined'] }
        refute(body.any? { |n| n.key?('containers') })
      end

      it 'gives one with the containers that are attached, and the service whose pod each one is' do
        get '/api/v1/networks/mkit'

        assert_equal %w[web-1 ext-httpbin], body['containers'].map { |c| c['name'] }
        assert_equal [{ 'service_id' => 1, 'service_name' => 'web', 'pod' => 'web-1' }, nil],
                     body['containers'].map { |c| c['used_by'] }
      end

      it 'answers 404 for a network that is not there, or a name the runtime would not accept' do
        get '/api/v1/networks/gone'
        assert_equal 404, last_response.status

        get '/api/v1/networks/bad%20name'
        assert_equal 404, last_response.status
      end

      it 'removes a network' do
        networks.expects(:remove).with('compose_default')
        delete '/api/v1/networks/compose_default'

        assert_equal 204, last_response.status
      end

      it 'answers 404 when there is no network to remove' do
        networks.expects(:remove).never
        delete '/api/v1/networks/gone'

        assert_equal 404, last_response.status
      end

      it 'answers 409 with the words of the runtime when containers are attached (it says 403)' do
        networks.stubs(:remove).raises(MKIt::Container::Error.new('network mkit has active endpoints', status: 403))
        delete '/api/v1/networks/mkit'

        assert_equal 409, last_response.status
        assert_match(/active endpoints/, body['error']['message'])
      end

      it 'prunes the empty networks that nothing needs, and says what would go on a dry run' do
        networks.expects(:remove).never
        post '/api/v1/networks/prune', dry_run: 'true'

        assert_equal true, body['dry_run']
        assert_equal ['compose_default'], body['items'].map { |i| i['name'] }
      end

      it 'removes what the prune offered' do
        networks.expects(:remove).with('compose_default')
        post '/api/v1/networks/prune'

        assert_equal ['compose_default'], body['items'].map { |i| i['name'] }
      end

      it 'answers 503 when the runtime is down' do
        networks.stubs(:list).raises(MKIt::Container::Error, 'cannot reach socket')
        get '/api/v1/networks'

        assert_equal 503, last_response.status
      end
    end

    # what the runtime says of one thing, as it says it (the runtime's own JSON: it is what the dashboard shows as its details)
    describe 'the inspect of a container, an image, a volume and a network' do
      let(:raw) { { 'Id' => 'abc', 'Config' => { 'Env' => ['DB_PASS=secret'] }, 'Anything' => [1, 2] } }

      before { authorized }

      it 'gives the JSON of a container as the runtime says it, the environment too' do
        containers.stubs(:find).with('web-1').returns(stub('info'))
        containers.stubs(:inspect_raw).with('web-1').returns(raw)
        get '/api/v1/containers/web-1/inspect'

        assert_equal 200, last_response.status
        assert_equal raw, body
      end

      it 'answers 404 for a container that is not there, or a name the runtime would not accept' do
        containers.stubs(:find).with('gone').returns(nil)
        containers.expects(:inspect_raw).never
        get '/api/v1/containers/gone/inspect'
        assert_equal 404, last_response.status

        get '/api/v1/containers/bad%20name/inspect'
        assert_equal 404, last_response.status
      end

      it 'gives the JSON of an image by its id' do
        images.stubs(:list).returns([MKIt::Container::Image.new(id: 'sha256:abc', tags: [])])
        images.stubs(:find).with('sha256:abc').returns(raw)
        get '/api/v1/images/sha256:abc/inspect'

        assert_equal raw, body
      end

      it 'answers 404 for an image that is not there, and does not ask the runtime for it' do
        images.stubs(:list).returns([])
        images.expects(:find).never
        get '/api/v1/images/sha256:gone/inspect'

        assert_equal 404, last_response.status
      end

      it 'gives the JSON of a volume, and 404 for one that is not there' do
        volumes.stubs(:find).with('data').returns(raw)
        volumes.stubs(:find).with('gone').returns(nil)
        get '/api/v1/volumes/data/inspect'
        assert_equal raw, body

        get '/api/v1/volumes/gone/inspect'
        assert_equal 404, last_response.status
      end

      it 'gives the JSON of a network, and 404 for one that is not there or a name the runtime would not accept' do
        networks.stubs(:find).with('mkit').returns(raw)
        networks.stubs(:find).with('gone').returns(nil)
        get '/api/v1/networks/mkit/inspect'
        assert_equal raw, body

        get '/api/v1/networks/gone/inspect'
        assert_equal 404, last_response.status

        get '/api/v1/networks/bad%20name/inspect'
        assert_equal 404, last_response.status
      end

      # the server cleans `..%2F` out of the path before the route (rack-protection), and a name that is a path never reaches the runtime
      it 'does not ask the runtime for a name that is a path (%2F)' do
        images.expects(:find).never
        volumes.expects(:find).never
        containers.stubs(:find).with('json').returns(nil)
        get '/api/v1/images/..%2Fcontainers%2Fjson/inspect'
        assert_equal 404, last_response.status

        get '/api/v1/volumes/..%2Fcontainers%2Fjson/inspect'
        assert_equal 404, last_response.status
      end

      it 'answers 503 when the runtime is down' do
        images.stubs(:list).raises(MKIt::Container::Error, 'cannot reach socket')
        get '/api/v1/images/sha256:abc/inspect'

        assert_equal 503, last_response.status
      end

      it 'asks for the key like the rest of the API' do
        header 'X-API-KEY', 'wrong'
        get '/api/v1/images/sha256:abc/inspect'

        assert_equal 401, last_response.status
      end
    end

    describe 'controlling a container' do
      before do
        containers.stubs(:find).with('ext-httpbin').returns(stub('info'))
        containers.stubs(:find).with('web-1').returns(stub('info'))
        containers.stubs(:find).with('gone').returns(nil)
        authorized
      end

      { 'start' => :start, 'stop' => :stop }.each do |action, method|
        it "#{action}s a container that is not a pod" do
          containers.expects(method).with('ext-httpbin')
          post "/api/v1/containers/ext-httpbin/#{action}"

          assert_equal 204, last_response.status
        end

        it "#{action}s the container of a pod too" do
          containers.expects(method).with('web-1')
          post "/api/v1/containers/web-1/#{action}"

          assert_equal 204, last_response.status
        end

        it "answers 404 when there is no container to #{action}" do
          containers.expects(method).never
          post "/api/v1/containers/gone/#{action}"

          assert_equal 404, last_response.status
        end
      end

      it 'removes a container' do
        containers.expects(:remove).with('ext-httpbin')
        delete '/api/v1/containers/ext-httpbin'

        assert_equal 204, last_response.status
      end

      it 'removes the container of a pod too' do
        containers.expects(:remove).with('web-1')
        delete '/api/v1/containers/web-1'

        assert_equal 204, last_response.status
      end

      it 'answers 404 when there is no container to remove' do
        containers.expects(:remove).never
        delete '/api/v1/containers/gone'

        assert_equal 404, last_response.status
      end

      it 'does not take a name the runtime would not give to a container' do
        containers.expects(:find).never
        containers.expects(:remove).never
        delete '/api/v1/containers/bad%20name'

        assert_equal 404, last_response.status
      end

      it 'answers 503 when the runtime is down' do
        containers.stubs(:find).with('ext-httpbin').raises(MKIt::Container::Error, 'cannot reach socket')
        post '/api/v1/containers/ext-httpbin/stop'

        assert_equal 503, last_response.status
      end
    end

    describe 'removing images and volumes' do
      def image(id, tags, containers: 0)
        MKIt::Container::Image.new(id: id, tags: tags, bytes: 100, shared_size: nil, containers: containers, created_at: Time.now)
      end

      def summary(id, name, state)
        MKIt::Container::ContainerSummary.new(id: id, name: name, image: 'img', state: state, status: state,
                                              created_at: Time.now, labels: { 'mkit.managed' => 'true' })
      end

      def volume(name, ref_count: 0)
        MKIt::Container::VolumeInfo.new(name: name, driver: 'local', mountpoint: '/v', bytes: 10, ref_count: ref_count,
                                        created_at: Time.now)
      end

      before do
        @services << service(id: 2, name: 'db', image: 'postgres:16', volumes: [ApiVolume.new('pgdata', 'docker')])
        images.stubs(:list).returns([image('sha256:a', ['old:1', 'old:2']), image('sha256:b', []), image('sha256:p', ['postgres:16'])])
        volumes.stubs(:list).returns([volume('scratch'), volume('pgdata')])
        authorized
      end

      it 'removes every tag of an image' do
        images.expects(:remove).with('old:1')
        images.expects(:remove).with('old:2')
        delete '/api/v1/images/sha256:a'

        assert_equal 204, last_response.status
      end

      it 'removes an image that a stopped service needs: the page asks for confirmation' do
        images.expects(:remove).with('postgres:16')
        delete '/api/v1/images/sha256:p'

        assert_equal 204, last_response.status
      end

      it 'answers 404 for an image that is not there' do
        delete '/api/v1/images/sha256:zzz'

        assert_equal 404, last_response.status
      end

      it 'answers 409 with the words of the runtime when a container uses the image' do
        images.stubs(:remove).raises(MKIt::Container::Error.new('image is being used by a container', status: 409))
        delete '/api/v1/images/sha256:b'

        assert_equal 409, last_response.status
        assert_match(/being used/, body['error']['message'])
      end

      it 'removes a volume' do
        volumes.expects(:remove).with('scratch')
        delete '/api/v1/volumes/scratch'

        assert_equal 204, last_response.status
      end

      it 'does not remove the volume of a service, even a stopped one' do
        volumes.expects(:remove).never
        delete '/api/v1/volumes/pgdata'

        assert_equal 409, last_response.status
        assert_match(/used by service 'db'/, body['error']['message'])
      end

      it 'names the services that use the volume, a few and then how many more' do
        (3..7).each { |id| @services << service(id: id, name: "svc#{id}", volumes: [ApiVolume.new('pgdata', 'docker')]) }
        delete '/api/v1/volumes/pgdata'

        assert_equal 409, last_response.status
        assert_match(/used by services 'db', 'svc3', 'svc4' and 3 more/, body['error']['message'])
      end

      it 'answers 404 for a volume that is not there' do
        delete '/api/v1/volumes/nope'

        assert_equal 404, last_response.status
      end

      it 'says what an image prune would remove without removing it' do
        images.expects(:remove).never
        post '/api/v1/images/prune', dry_run: 'true'

        assert_equal 200, last_response.status
        assert_equal true, body['dry_run']
        assert_equal ['old:1, old:2', 'sha256:b'], body['items'].map { |i| i['name'] }
        assert_equal 200, body['bytes']
      end

      it 'prunes the images that nothing needs' do
        %w[old:1 old:2 sha256:b].each { |ref| images.expects(:remove).with(ref) }
        post '/api/v1/images/prune'

        assert_equal false, body['dry_run']
        assert_equal 200, body['bytes']
        assert_equal [], body['failed']
      end

      it 'prunes the volumes that nothing needs, and not the one of a stopped service' do
        volumes.expects(:remove).with('scratch')
        volumes.expects(:remove).with('pgdata').never
        post '/api/v1/volumes/prune'

        assert_equal ['scratch'], body['items'].map { |i| i['name'] }
      end

      it 'prunes the stopped containers of mkit that no pod owns, and not the ones of a pod' do
        containers.stubs(:list).returns([
          summary('a', 'web-1', 'exited'), summary('b', 'gone', 'exited'),
          summary('c', 'running-gone', 'running')
        ])
        containers.expects(:remove).with('gone')
        post '/api/v1/containers/prune'

        assert_equal ['gone'], body['items'].map { |i| i['name'] }
      end

      it 'says what a container prune would remove without removing it' do
        containers.stubs(:list).returns([summary('b', 'gone', 'exited')])
        containers.expects(:remove).never
        post '/api/v1/containers/prune', dry_run: 'true'

        assert_equal true, body['dry_run']
        assert_equal ['gone'], body['items'].map { |i| i['name'] }
      end

      it 'answers 503 when the runtime is down' do
        images.stubs(:list).raises(MKIt::Container::Error, 'cannot reach socket')
        post '/api/v1/images/prune'

        assert_equal 503, last_response.status
      end
    end

    %w[containers images volumes].each do |kind|
      it "answers 503 in JSON when the runtime is down (#{kind})" do
        send(kind).stubs(:list).raises(MKIt::Container::Error, 'cannot reach socket')
        authorized
        get "/api/v1/#{kind}"

        assert_equal 503, last_response.status
        assert_match(/not available: cannot reach socket/, body['error']['message'])
      end
    end

    describe 'the overview' do
      let(:info) do
        MKIt::Container::SystemInfo.new(name: 'h', version: '29', api_version: '1.57', os: 'L', kernel: '5', driver: 'overlay2',
                                        root_dir: '/d', cpus: 1, memory: 1, containers_total: 1, containers_running: 1, images: 1)
      end

      before do
        containers.stubs(:list).returns([])
        images.stubs(:list).returns([])
        cat = MKIt::Container::UsageCategory.new(total: 1, active: 1, bytes: 1, reclaimable: 0)
        system.stubs(:usage).returns(MKIt::Container::DiskUsage.new(images: cat, containers: cat, volumes: cat, build_cache: cat))
        MKIt::Host.stubs(:new).returns(stub(snapshot: { 'cpus' => 1, 'load' => nil, 'memory' => nil }))
        MKIt::Health.stubs(:of).returns(stub(to_h: { 'healthy' => true, 'loops' => [] }))
        MKIt::DatabaseStatus.stubs(:current).returns(stub(to_h: { 'path' => '/var/lib/mkit/development.sqlite', 'volatile' => false }))
      end

      it 'has mkit, the services, the pods, the host, the database and the runtime' do
        system.stubs(:info).returns(info)
        authorized
        get '/api/v1/overview'

        assert_equal 200, last_response.status
        assert_equal %w[database docker host mkit pods services], body.keys.sort
        assert_equal false, body['database']['volatile']
        assert_equal MKIt::Container::Registry.runtime, body['mkit']['runtime']
        assert_equal [1, true], [body['services']['total'], body['docker']['available']]
        assert_equal({ 'RUNNING' => 1 }, body['pods']['by_phase'])
      end

      it 'still answers, with docker not available, when the runtime is down' do
        system.stubs(:info).raises(MKIt::Container::Error, 'cannot reach socket')
        authorized
        get '/api/v1/overview'

        assert_equal 200, last_response.status
        assert_equal false, body['docker']['available']
        assert_equal 1, body['services']['total']
      end
    end
  end

  describe 'the autoscaler of a service' do
    let(:collector) { stub('collector') }

    before do
      MKIt::System.stubs(:[]).with(:collector).returns(collector)
      Service.stubs(:find_by_id).with('1').returns(@services.first)
    end

    it 'says its status, with the CPU of the pods the autoscaler counts' do
      collector.expects(:utilization).with('web', has_key(:ready_since)).returns(0.5)
      authorized
      get '/api/v1/services/1/hpa'

      assert_equal 200, last_response.status
      assert_equal [true, true, 50.0], body.values_at('configured', 'enabled', 'utilization')
    end

    it 'turns it on and answers with the status' do
      collector.stubs(:utilization).returns(nil)
      @services.first.expects(:enable_hpa!)
      authorized
      put '/api/v1/services/1/hpa', { enabled: true }.to_json

      assert_equal 200, last_response.status
    end

    it 'turns it off' do
      collector.stubs(:utilization).returns(nil)
      @services.first.expects(:disable_hpa!)
      authorized
      put '/api/v1/services/1/hpa', { enabled: false }.to_json

      assert_equal 200, last_response.status
    end

    it 'refuses a body that does not say true or false' do
      @services.first.expects(:enable_hpa!).never
      @services.first.expects(:disable_hpa!).never
      authorized
      put '/api/v1/services/1/hpa', { enabled: 'maybe' }.to_json

      assert_equal 400, last_response.status
      assert_match(/enabled must be true or false/, body['error']['message'])
    end

    it 'gives the reason when the service cannot have it on: 400' do
      @services.first.expects(:enable_hpa!).raises(MKIt::InvalidConfigurationException, 'service web has no autoscale block')
      authorized
      put '/api/v1/services/1/hpa', { enabled: true }.to_json

      assert_equal 400, last_response.status
      assert_match(/no autoscale block/, body['error']['message'])
    end

    it 'answers 404 for a service that is not there' do
      authorized
      get '/api/v1/services/9/hpa'

      assert_equal 404, last_response.status
    end
  end

  describe 'metrics' do
    let(:readings) { [] }
    let(:collector) { stub('collector', readings: readings, age: nil) }
    let(:info) do
      MKIt::Container::SystemInfo.new(name: 'h', version: '29', api_version: '1.57', os: 'L', kernel: '5', driver: 'overlay2',
                                      root_dir: '/d', cpus: 1, memory: 1, containers_total: 2, containers_running: 1, images: 1)
    end

    before do
      MKIt::Host.stubs(:new).returns(stub(snapshot: { 'cpus' => 1, 'load' => nil, 'memory' => nil }))
      MKIt::Health.stubs(:of).returns(stub(to_h: { 'healthy' => true, 'loops' => [] }))
      MKIt::DatabaseStatus.stubs(:current).returns(stub(to_h: { 'bytes' => 10, 'jobs' => {} }))
      runtime = stub('runtime', system: system)
      MKIt::Container::Registry.stubs(:api).returns(runtime)
      MKIt::System.stubs(:[]).with(:collector).returns(collector)
      MKIt::System.stubs(:[]).with(:autoscaler).returns(stub('autoscaler', observations: {}))
      MKIt::System.stubs(:[]).with(:dns_stats).returns(MKIt::DnsStats.new)
      collector.stubs(:utilization).returns(nil)
    end

    it 'does not ask the runtime about itself at every scrape (Podman takes a second to say it)' do
      system.expects(:info).once.returns(info)
      2.times { get '/metrics' }

      assert_equal 200, last_response.status
      assert_includes last_response.body, "mkit_runtime_up 1\n"
    end

    let(:system) { stub('system') }

    describe 'the pods' do
      let(:runtime) { stub('runtime', system: system) }
      def reading(**values)
        MKIt::Collector::Reading.new(**{ service: 'web', pod: 'web-1', container: 'c1', cpu_seconds: 3.5,
                                         memory_bytes: 2048 }.merge(values))
      end

      before do
        MKIt::Container::Registry.stubs(:api).returns(runtime)
        system.stubs(:info).returns(info)
        collector.stubs(:age).returns(4.0)
      end

      describe 'with the collector having read them' do
        let(:readings) { [reading(cpu_request_cores: 0.25, memory_limit_bytes: 134_217_728), reading(pod: 'web-2', cpu_seconds: 1.0)] }

        it 'says what the collector read, without asking the runtime for it' do
          Service.stubs(:all).returns([service])
          get '/metrics'

          assert_equal 200, last_response.status
          assert_includes last_response.body, %(mkit_pod_cpu_usage_seconds_total{service="web",pod="web-1"} 3.5\n)
          assert_includes last_response.body, %(mkit_pod_memory_usage_bytes{service="web",pod="web-1"} 2048\n)
          assert_includes last_response.body, %(mkit_pod_cpu_request_cores{service="web",pod="web-1"} 0.25\n)
          assert_includes last_response.body, %(mkit_pod_memory_limit_bytes{service="web",pod="web-1"} 134217728\n)
          assert_includes last_response.body, "mkit_collector_age_seconds 4.0\n"
        end

        it 'says the CPU utilization of each service, and the pods it may have' do
          Service.stubs(:all).returns([service.tap { |s| s.resource = ApiResource.new('128m', 5)
                                      s.min_replicas = 2 }])
          collector.stubs(:utilization).with('web').returns(0.6)
          get '/metrics'

          assert_includes last_response.body, %(mkit_service_cpu_utilization_ratio{service="web"} 0.6\n)
          assert_includes last_response.body, %(mkit_service_replicas{service="web",kind="min"} 2\n)
          assert_includes last_response.body, %(mkit_service_replicas{service="web",kind="max"} 5\n)
          assert_includes last_response.body, %(mkit_service_replicas{service="web",kind="desired"} 2\n)
        end
      end

      describe 'with the collector having read none (the runtime is down, or nothing runs)' do
        it 'answers without the pods' do
          Service.stubs(:all).returns([service])
          system.stubs(:info).raises(MKIt::Container::Error, 'cannot reach socket')
          collector.stubs(:age).returns(nil)
          get '/metrics'

          assert_equal 200, last_response.status
          assert_includes last_response.body, "mkit_runtime_up 0\n"
          refute_includes last_response.body, 'mkit_pod_cpu_usage'
          refute_includes last_response.body, 'mkit_collector_age'
        end
      end
    end

    it 'answers in the text of Prometheus' do
      system.stubs(:info).returns(info)
      get '/metrics'

      assert_equal 200, last_response.status
      assert_match(%r{\Atext/plain; version=0\.0\.4}, last_response.content_type)
      assert_includes last_response.body, %(mkit_services{status="RUNNING"} 1\n)
      assert_includes last_response.body, "mkit_runtime_up 1\n"
    end

    it 'is open: it asks for no key, and a key does not change it' do
      system.stubs(:info).returns(info)
      get '/metrics'
      assert_equal 200, last_response.status

      authorized
      get '/metrics'
      assert_equal 200, last_response.status
    end

    it 'is the only path that is open: the API still asks for a key, and a bearer token does not open it' do
      get '/api/v1/services'
      assert_equal 401, last_response.status

      header 'Authorization', "Bearer #{KEY}"
      get '/api/v1/services'
      assert_equal 401, last_response.status
    end

    it 'still answers, with the runtime down, when it does not answer' do
      system.stubs(:info).raises(MKIt::Container::Error, 'cannot reach socket')
      get '/metrics'

      assert_equal 200, last_response.status
      assert_includes last_response.body, "mkit_runtime_up 0\n"
    end
  end

  describe 'host and health' do
    it 'has the host' do
      MKIt::Host.stubs(:new).returns(stub(snapshot: { 'cpus' => 2, 'load' => [0.1, 0.2, 0.3], 'memory' => nil }))
      authorized
      get '/api/v1/host'

      assert_equal 2, body['cpus']
    end

    it 'is 200 when the loops of the daemon tick' do
      MKIt::Health.stubs(:of).returns(stub(healthy?: true, to_h: { 'healthy' => true, 'loops' => [] }))
      authorized
      get '/api/v1/health'

      assert_equal 200, last_response.status
      assert_equal true, body['healthy']
    end

    it 'is 503 when one is stuck, and says which' do
      loops = [{ 'name' => 'supervisor', 'healthy' => false, 'last_tick_at' => nil, 'last_error' => 'boom' }]
      MKIt::Health.stubs(:of).returns(stub(healthy?: false, to_h: { 'healthy' => false, 'loops' => loops }))
      authorized
      get '/api/v1/health'

      assert_equal 503, last_response.status
      assert_equal 'supervisor', body['loops'].first['name']
    end
  end

  describe 'ready' do
    it 'is 200 when the daemon can do its work' do
      MKIt::Readiness.stubs(:current).returns(stub(ready?: true, to_h: { 'ready' => true, 'checks' => [] }))
      authorized
      get '/api/v1/ready'

      assert_equal 200, last_response.status
      assert_equal true, body['ready']
    end

    it 'is 503 when the runtime is down, and says what is missing' do
      checks = [{ 'name' => 'runtime', 'ok' => false, 'since' => nil, 'error' => 'cannot reach socket' }]
      MKIt::Readiness.stubs(:current).returns(stub(ready?: false, to_h: { 'ready' => false, 'checks' => checks }))
      authorized
      get '/api/v1/ready'

      assert_equal 503, last_response.status
      assert_equal 'runtime', body['checks'].first['name']
    end
  end

  describe 'a path that is not an endpoint' do
    it 'answers 404 in JSON' do
      authorized
      get '/api/v1/nope'

      assert_equal 404, last_response.status
      assert_match(/No such endpoint/, body['error']['message'])
    end
  end

  describe 'the tags of a service' do
    before do
      Service.stubs(:find_by_id).with('1').returns(@services.first)
      authorized
    end

    it 'adds and removes tags, and answers with the service' do
      @services.first.tags << 'old'
      put '/api/v1/services/1/tags', { add: %w[load-test], remove: %w[old] }.to_json

      assert_equal 200, last_response.status
      assert_equal %w[load-test], body['tags']
    end

    it 'answers 400 when a tag is not valid' do
      @services.first.stubs(:retag!).raises(MKIt::InvalidConfigurationException, 'tag "X" must be lower case')
      put '/api/v1/services/1/tags', { add: %w[X] }.to_json

      assert_equal 400, last_response.status
    end

    it 'answers 400 for a body that is not JSON' do
      put '/api/v1/services/1/tags', 'not json'

      assert_equal 400, last_response.status
    end

    it 'lists only the services that have the tags asked for' do
      Service.stubs(:tagged).with('a,b').returns([@services.first])
      get '/api/v1/services?tag=a,b'

      assert_equal %w[web], body.map { |s| s['name'] }
    end
  end

  describe 'the definition of a service' do
    let(:yaml) { "service:\n  name: web\n  image: nginx\n" }
    let(:yaml_header) { { 'CONTENT_TYPE' => 'text/yaml' } }

    before do
      Service.stubs(:find_by_id).with('1').returns(@services.first)
      authorized
    end

    it 'shows it as the YAML of `mkit create`' do
      @services.first.expects(:to_h).with({ details: false }).returns('service' => { 'name' => 'web', 'image' => 'nginx' })
      get '/api/v1/services/1/config'

      assert_equal 200, last_response.status
      assert_equal({ 'service' => { 'name' => 'web', 'image' => 'nginx' } }, YAML.safe_load(body['config']))
    end

    it 'shows it with the details (status, ip, pods) when asked' do
      @services.first.expects(:to_h).with({ details: true }).returns('service' => { 'name' => 'web', 'status' => 'RUNNING' })
      get '/api/v1/services/1/config', details: 'true'

      assert_equal 'RUNNING', YAML.safe_load(body['config']).dig('service', 'status')
    end

    it 'creates a service from a YAML and answers 201 with it' do
      Service.expects(:create).with({ 'service' => { 'name' => 'web', 'image' => 'nginx' } }).returns(@services.first)
      post '/api/v1/services', yaml, yaml_header

      assert_equal 201, last_response.status
      assert_equal 'web', body['name']
    end

    it 'does not create a service that exists, and says so (409)' do
      Service.stubs(:create).raises(MKIt::ServiceAlreadyExists.new("Service 'web' already exists"))
      post '/api/v1/services', yaml, yaml_header

      assert_equal 409, last_response.status
      assert_match(/already exists/, body['error']['message'])
    end

    it 'answers 400 for a body that is not YAML, or has no service' do
      Service.expects(:create).never
      post '/api/v1/services', "service: [unclosed\n", yaml_header
      assert_equal 400, last_response.status
      assert_match(/invalid YAML/, body['error']['message'])

      post '/api/v1/services', "name: web\n", yaml_header
      assert_equal 400, last_response.status
      assert_match(/service/, body['error']['message'])

      post '/api/v1/services', '', yaml_header
      assert_equal 400, last_response.status
    end

    it 'updates a service from a YAML: a rolling update, so 202 with the service' do
      @services.first.expects(:update!).with({ 'service' => { 'name' => 'web', 'image' => 'nginx' } })
      put '/api/v1/services/1', yaml, yaml_header

      assert_equal 202, last_response.status
      assert_equal 'web', body['name']
    end

    it 'says the tags a definition without them removed' do
      @services.first.stubs(:update!)
      @services.first.stubs(:removed_tags).returns(%w[load-test])
      put '/api/v1/services/1', yaml, yaml_header

      assert_equal %w[load-test], body['tags_removed']
    end

    it 'answers 400 when the YAML is of another service' do
      @services.first.stubs(:update!).raises(MKIt::ServiceNameMismatch.new('name does not match'))
      put '/api/v1/services/1', yaml, yaml_header

      assert_equal 400, last_response.status
    end

    it 'removes it: publishes the job and answers 202 with the service as it is' do
      MkitJob.expects(:publish).with(topic: :delete_service, service_id: 1)
      delete '/api/v1/services/1'

      assert_equal 202, last_response.status
      assert_equal 'web', body['name']
    end

    it 'answers 404 for a service that is not there' do
      delete '/api/v1/services/nope'

      assert_equal 404, last_response.status
    end
  end

  describe 'operations on a service' do
    before { Service.stubs(:find_by_id).with('1').returns(@services.first) }

    it 'starts it: publishes the job and answers 202 with the service' do
      MkitJob.expects(:publish).with(topic: :start_service, service_id: 1)
      authorized
      put '/api/v1/services/1/start'

      assert_equal 202, last_response.status
      assert_equal 'web', body['name']
    end

    it 'stops it' do
      MkitJob.expects(:publish).with(topic: :stop_service, service_id: 1)
      authorized
      put '/api/v1/services/1/stop'

      assert_equal 202, last_response.status
    end

    it 'restarts it: stops and then starts' do
      order = sequence('jobs')
      MkitJob.expects(:publish).with(topic: :stop_service, service_id: 1).in_sequence(order)
      MkitJob.expects(:publish).with(topic: :start_service, service_id: 1).in_sequence(order)
      authorized
      put '/api/v1/services/1/restart'

      assert_equal 202, last_response.status
    end

    it 'rolls it out: replaces its pods by new ones, as a job' do
      MkitJob.expects(:publish).with(topic: :rollout_service, service_id: 1)
      authorized
      put '/api/v1/services/1/rollout'

      assert_equal 202, last_response.status
    end

    it 'scales it: publishes the job with the number and answers 202' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: 1, data: { replicas: 4 })
      authorized
      put '/api/v1/services/1/scale', { replicas: 4 }.to_json

      assert_equal 202, last_response.status
    end

    it 'scales it with the bounds when the body has them' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: 1, data: { replicas: 2, max_replicas: 6 })
      authorized
      put '/api/v1/services/1/scale', { replicas: 2, max_replicas: 6 }.to_json

      assert_equal 202, last_response.status
    end

    it 'changes only the bounds when the body has only them' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: 1, data: { min_replicas: 2, max_replicas: 6 })
      authorized
      put '/api/v1/services/1/scale', { min_replicas: 2, max_replicas: 6 }.to_json

      assert_equal 202, last_response.status
    end

    it 'refuses what the service does not accept: 400, nothing published' do
      @services.first.expects(:check_scale).with({ replicas: 6 }).raises(MKIt::InvalidConfigurationException, 'replicas (6) must be between min_replicas (1) and max_replicas (4)')
      MkitJob.expects(:publish).never
      authorized
      put '/api/v1/services/1/scale', { replicas: 6 }.to_json

      assert_equal 400, last_response.status
      assert_match(/replicas \(6\) must be between/, body['error']['message'])
    end

    [0, -2, 'x', 2.5].each do |replicas|
      it "refuses to scale to #{replicas.inspect}: 400, nothing published" do
        MkitJob.expects(:publish).never
        authorized
        put '/api/v1/services/1/scale', { replicas: replicas }.to_json

        assert_equal 400, last_response.status
        assert_match(/replicas must be a whole number/, body['error']['message'])
      end
    end

    it 'refuses to scale without a body' do
      MkitJob.expects(:publish).never
      authorized
      put '/api/v1/services/1/scale'

      assert_equal 400, last_response.status
    end

    it 'finds the service by name too' do
      Service.stubs(:find_by_name).with('web').returns(@services.first)
      MkitJob.expects(:publish).with(topic: :start_service, service_id: 1)
      authorized
      put '/api/v1/services/web/start'

      assert_equal 202, last_response.status
    end

    %w[start stop restart rollout scale].each do |operation|
      it "answers 404 in JSON and publishes nothing for a service that does not exist (#{operation})" do
        MkitJob.expects(:publish).never
        authorized
        put "/api/v1/services/nope/#{operation}"

        assert_equal 404, last_response.status
        assert_match(/Couldn't find Service 'nope'/, body['error']['message'])
      end

      it "needs the key (#{operation})" do
        MkitJob.expects(:publish).never
        put "/api/v1/services/1/#{operation}"

        assert_equal 401, last_response.status
      end
    end

    it 'does not start anything with a GET' do
      MkitJob.expects(:publish).never
      authorized
      get '/api/v1/services/1/start'

      assert_equal 404, last_response.status
    end
  end

  describe 'removing a pod' do
    let(:victim) { pod('web-1') }
    let(:srv) { service(pods: [victim, pod('web-2')]) }

    before do
      Service.stubs(:find_by_id).with('1').returns(srv)
      srv.stubs(:find_pod_by_id_or_name).with('web-1').returns(victim)
      srv.stubs(:find_pod_by_id_or_name).with('nope').returns(nil)
      srv.stubs(:reload).returns(srv)
    end

    it 'removes it gracefully by default (a new pod first) and answers 202 with the service' do
      srv.expects(:remove_pod).with(victim, graceful: true)
      authorized
      delete '/api/v1/services/1/pods/web-1'

      assert_equal 202, last_response.status
      assert_equal 'web', body['name']
    end

    it 'kills it now with graceful=false' do
      srv.expects(:remove_pod).with(victim, graceful: false)
      authorized
      delete '/api/v1/services/1/pods/web-1?graceful=false'

      assert_equal 202, last_response.status
    end

    it 'answers 404 in JSON for a pod that is not of the service, and removes nothing' do
      srv.expects(:remove_pod).never
      authorized
      delete '/api/v1/services/1/pods/nope'

      assert_equal 404, last_response.status
      assert_match(/Couldn't find Pod 'nope'/, body['error']['message'])
    end

    it 'answers 404 for a service that does not exist' do
      authorized
      delete '/api/v1/services/none/pods/web-1'

      assert_equal 404, last_response.status
      assert_match(/Couldn't find Service 'none'/, body['error']['message'])
    end

    it 'needs the key' do
      srv.expects(:remove_pod).never
      delete '/api/v1/services/1/pods/web-1'

      assert_equal 401, last_response.status
    end
  end

  # the order of bin/mkitd: the api in front of the controllers of the text endpoints
  describe 'in front of the other controllers' do
    LEGACY = Class.new(MKIt::Server) { get('/services') { "legacy\n" } } unless defined?(LEGACY)

    def app
      Rack::Builder.new do
        use ApiController
        run LEGACY
      end
    end

    it 'answers the 401 of an api path in JSON' do
      get '/api/v1/services'

      assert_equal 401, last_response.status
      assert_equal 401, body['error']['code']
    end

    it 'leaves the 401 of the other paths as text' do
      get '/services'

      assert_equal 401, last_response.status
      assert_match(/Unauthorized/, last_response.body)
      assert_nil((JSON.parse(last_response.body) rescue nil))
    end

    it 'lets a request with the key through to the other controllers' do
      authorized
      get '/services'

      assert_equal 200, last_response.status
      assert_equal "legacy\n", last_response.body
    end

    it 'answers a path of the api that does not exist in JSON, not with the page of the last app' do
      authorized
      get '/api/v1/nope'

      assert_equal 404, last_response.status
      assert_equal 404, body['error']['code']
    end
  end
end
