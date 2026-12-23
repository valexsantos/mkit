# frozen_string_literal: true

require 'spec_helper'
require 'support/in_memory_db'
require 'support/logger'
require 'rack/test'
require 'sinatra/base'
require 'yaml'
require 'tempfile'
require 'mkit/config/config'
require 'mkit/app/mkit_server'
require 'mkit/app/model/service'
require 'mkit/app/model/mkit_job'
require 'mkit/app/model/workflow_run'
require_relative '../../db/migrate/013_create_workflow_runs'
require_relative '../../db/migrate/014_workflow_run_attempts'
require_relative '../../db/migrate/015_pod_desired_state'
require_relative '../../db/migrate/016_pod_startup_ok'
require_relative '../../db/migrate/017_pod_creation_error'
require_relative '../../db/migrate/018_service_termination'
require_relative '../../db/migrate/019_pod_draining'
require_relative '../../db/migrate/024_pod_ready_at'
require_relative '../../db/migrate/020_service_desired_state'
require_relative '../../db/migrate/022_service_autoscale'
require_relative '../../db/migrate/023_service_autoscale_config'
require_relative '../../db/migrate/028_service_tags'

ActiveRecord::Schema.define do
  create_table :services, force: true do |t|
    t.string :name
    t.string :image
    t.string :pods_network
    t.integer :version
  end
  create_table :pods, force: true do |t|
    t.string :name
    t.string :pod_id
    t.string :ip
    t.string :image
    t.string :status
    t.integer :service_id
    t.integer :version
    t.boolean :live, default: false, null: false
  end
  create_table :dns_hosts, force: true do |t|
    t.integer :pod_id
    t.integer :service_id
    t.string :name
    t.string :ip
  end
end
CreateWorkflowRuns.new.up
WorkflowRunAttempts.new.up
PodDesiredState.new.up
PodStartupOk.new.up
PodCreationError.new.up
PodDraining.new.up
PodReadyAt.new.up
ServiceTermination.new.up
ServiceDesiredState.new.up
ServiceAutoscale.new.up
ServiceAutoscaleConfig.new.up
ServiceTags.new.up
Service.reset_column_information
WorkflowRun.reset_column_information

MKIt::System = {} unless MKIt.const_defined?(:System)
require 'mkit/app/controllers/services_controller'

# the text endpoints (what `mkit` calls); the answers are text, never JSON
describe ServicesController do
  include Rack::Test::Methods

  KEY = 'test-key' unless defined?(KEY)

  def app
    ServicesController
  end

  def self.config_file
    @config_file ||= Tempfile.new(['mkit', '.yml']).tap do |f|
      f.write({ 'mkit' => { 'clients' => [{ 'id' => KEY }] } }.to_yaml)
      f.flush
    end
  end

  describe 'DELETE /services/:id/pods/:pod_id' do
    before do
      MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
      MKIt::Readiness.stubs(:current).returns(stub(ready?: true, notice: nil))
      header 'X-API-KEY', KEY
      Pod.delete_all
      Service.delete_all
      srv = Service.create!(name: 'web', version: 1)
      Pod.create!(name: 'abc123abc123', service_id: srv.id)
      Pod.any_instance.stubs(:kill!)
      MKIt::ServiceList.stubs(:new).returns(stub(to_s: "ID  NAME\n"))
    end

    it 'removes the pod gracefully by default and answers with the service, as text' do
      Service.any_instance.expects(:remove_pod).with { |pod, graceful:| pod.name == 'abc123abc123' && graceful }
      delete '/services/web/pods/abc123abc123'

      assert_equal 200, last_response.status
      assert_equal "ID  NAME\n", last_response.body
    end

    it 'kills it now with graceful=false' do
      Service.any_instance.expects(:remove_pod).with { |pod, graceful:| pod.name == 'abc123abc123' && !graceful }
      delete '/services/web/pods/abc123abc123?graceful=false'

      assert_equal 200, last_response.status
    end

    it 'says in plain text that the pod is not there, and removes nothing' do
      Service.any_instance.expects(:remove_pod).never
      delete '/services/web/pods/nope'

      assert_equal 404, last_response.status
      assert_equal "Couldn't find Pod 'nope'\n", last_response.body
    end

    it 'says in plain text that the service is not there' do
      delete '/services/none/pods/abc123abc123'

      assert_equal 404, last_response.status
      assert_equal "Couldn't find Service 'none'\n", last_response.body
    end
  end

  describe 'the tags of a service' do
    before do
      MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
      MKIt::Readiness.stubs(:current).returns(stub(ready?: true, notice: nil))
      header 'X-API-KEY', KEY
      Pod.delete_all
      Service.delete_all
      @srv = Service.create!(name: 'web', version: 1, tags: %w[old])
      MKIt::ServiceList.stubs(:new).returns(stub(to_s: "ID  NAME\n"))
    end

    it 'adds and removes the tags of the service' do
      put '/services/web/tags?add=load-test,kafka&remove=old'

      assert_equal 200, last_response.status
      assert_equal %w[load-test kafka], @srv.reload.tags
    end

    it 'answers 400 for a tag that is not valid, and keeps the ones it had' do
      put '/services/web/tags?add=Not%20Valid'

      assert_equal 400, last_response.status
      assert_equal %w[old], @srv.reload.tags
    end

    it 'says the tags an update without them removed' do
      @srv.stubs(:update!)
      @srv.stubs(:removed_tags).returns(%w[old])
      Service.stubs(:find_by_name).with('web').returns(@srv)
      file = Tempfile.new(['web', '.yml']).tap { |f| f.write("service:\n  name: web\n"); f.flush }
      put '/services/web', file: Rack::Test::UploadedFile.new(file.path, 'text/yaml')

      assert_equal "tags removed: old\nID  NAME\n", last_response.body
    end

    it 'lists only the services that have the tags' do
      Service.create!(name: 'other', version: 1)
      MKIt::ServiceList.unstub(:new)
      MKIt::ServiceList.expects(:new).with { |list, **| list.map(&:name) == %w[web] }.returns(stub(to_s: "ok\n"))
      get '/services?tag=old'

      assert_equal 200, last_response.status
    end
  end

  describe 'PUT /services/:id/scale' do
    before do
      MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
      MKIt::Readiness.stubs(:current).returns(stub(ready?: true, notice: nil))
      header 'X-API-KEY', KEY
      Pod.delete_all
      Service.delete_all
      @srv = Service.create!(name: 'web', version: 1)
      @srv.stubs(:resource).returns(Struct.new(:min_replicas, :max_replicas).new(1, 4))
      Service.stubs(:find_by_name).with('web').returns(@srv)
      MKIt::ServiceList.stubs(:new).returns(stub(to_s: "ID  NAME\n"))
    end

    it 'publishes the job with the number and answers with the service, as text' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: @srv.id, data: { replicas: 3 })
      put '/services/web/scale?replicas=3'

      assert_equal 200, last_response.status
      assert_equal "ID  NAME\n", last_response.body
    end

    it 'takes the number in the path too, as older clients send it' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: @srv.id, data: { replicas: 3 })
      put '/services/web/scale/3'

      assert_equal 200, last_response.status
    end

    it 'publishes the bounds alone, with no number' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: @srv.id, data: { min_replicas: 2, max_replicas: 6 })
      put '/services/web/scale?min_replicas=2&max_replicas=6'

      assert_equal 200, last_response.status
    end

    it 'publishes the number with a max that makes room for it' do
      MkitJob.expects(:publish).with(topic: :scale_service, service_id: @srv.id, data: { replicas: 6, max_replicas: 6 })
      put '/services/web/scale?replicas=6&max_replicas=6'

      assert_equal 200, last_response.status
    end

    it 'refuses a number outside the bounds: 400, nothing published' do
      MkitJob.expects(:publish).never
      put '/services/web/scale?replicas=6'

      assert_equal 400, last_response.status
      assert_match(/replicas \(6\) must be between min_replicas \(1\) and max_replicas \(4\)/, last_response.body)
    end

    it 'refuses a number that is not 1 or more, publishing nothing' do
      MkitJob.expects(:publish).never
      put '/services/web/scale/0'

      assert_equal 400, last_response.status
      assert_match(/replicas must be a whole number/, last_response.body)
    end

    it 'refuses a request with nothing to scale' do
      MkitJob.expects(:publish).never
      put '/services/web/scale'

      assert_equal 400, last_response.status
      assert_match(/replicas, --min or --max/, last_response.body)
    end

    it 'says in plain text that the service is not there' do
      Service.stubs(:find_by_name).with('none').returns(nil)
      put '/services/none/scale?replicas=2'

      assert_equal 404, last_response.status
    end
  end

  describe 'the autoscaler of a service' do
    before do
      MKIt::Config.stubs(:config_file).returns(self.class.config_file.path)
      MKIt::Readiness.stubs(:current).returns(stub(ready?: true, notice: nil))
      header 'X-API-KEY', KEY
      Pod.delete_all
      Service.delete_all
      @srv = Service.create!(name: 'web', version: 1)
      Service.stubs(:find_by_name).with('web').returns(@srv)
      Service.stubs(:find_by_name).with('none').returns(nil)
      MKIt::ServiceList.stubs(:new).returns(stub(to_s: "ID  NAME\n"))
      MKIt::System.stubs(:[]).with(:collector).returns(stub(utilization: 0.834))
    end

    it 'turns it on and answers with the service, as text' do
      @srv.expects(:enable_hpa!)
      put '/services/web/hpa/on'

      assert_equal 200, last_response.status
      assert_equal "ID  NAME\n", last_response.body
    end

    it 'turns it off' do
      @srv.expects(:disable_hpa!)
      put '/services/web/hpa/off'

      assert_equal 200, last_response.status
    end

    it 'refuses what is not on or off' do
      @srv.expects(:enable_hpa!).never
      put '/services/web/hpa/maybe'

      assert_equal 400, last_response.status
      assert_match(/on or off/, last_response.body)
    end

    it 'says its status as text, with the reading or the lack of it' do
      @srv.stubs(:hpa_status).returns('configured' => true, 'enabled' => true, 'current' => 3, 'desired' => 3, 'min' => 2,
                                      'max' => 6, 'target' => 70, 'utilization' => 83.4, 'last_scaled_at' => nil,
                                      'warnings' => ['too many cores'])
      get '/services/web/hpa'

      assert_equal 200, last_response.status
      assert_match(/^web$/, last_response.body)
      assert_match(/autoscaler\s+on/, last_response.body)
      assert_match(/utilization \(%\)\s+83.4/, last_response.body)
      assert_match(/last change\s+-/, last_response.body)
      assert_match(/warning: too many cores/, last_response.body)
    end

    it 'says there is no reading when the collector has none' do
      @srv.stubs(:hpa_status).returns('configured' => true, 'enabled' => false, 'current' => 1, 'desired' => 1, 'min' => 1,
                                      'max' => 3, 'target' => 70, 'utilization' => nil, 'last_scaled_at' => nil, 'warnings' => [])
      get '/services/web/hpa'

      assert_match(/utilization \(%\)\s+no reading/, last_response.body)
      assert_match(/autoscaler\s+off/, last_response.body)
    end

    it 'says in plain text that the service is not there' do
      put '/services/none/hpa/on'

      assert_equal 404, last_response.status
    end
  end
end
