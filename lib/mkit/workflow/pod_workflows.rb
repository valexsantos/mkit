# frozen_string_literal: true

require 'mkit/container/registry'
require 'mkit/vault/errors'
require 'mkit/workflow/definition'
require 'mkit/workflow/settings'

module MKIt
  module Workflow
    # Creates and starts the container of a pod (shared by the workflows that bring a pod up)
    module RunsPodContainer
      def initialize(containers: Container::Registry.api.containers, networks: Container::Registry.api.networks)
        super()
        @containers = containers
        @networks = networks
      end

      private

      # Idempotent: a container that already exists (another creation, or this step running again after a daemon
      # restart) is started instead of created. Returns false, doing nothing, when the pod no longer exists.
      def run_pod_container(pod_name)
        pod = Pod.find_by_name(pod_name)
        if pod.nil?
          MKItLogger.warn("pod #{pod_name} no longer exists, not creating its container")
          return false
        end

        @containers.find(pod_name) ? start(pod_name) : create(pod_name, pod)
        pod.want(Pod::RUNNING) # once it runs: a failed creation is not retried by the supervisor
        pod.update(creation_error: nil) if pod.creation_error
        true
      end

      def start(pod_name)
        MKItLogger.info("pod #{pod_name} already has a container, starting it")
        @containers.start(pod_name)
      end

      def create(pod_name, pod)
        spec = pod.container_spec
        MKItLogger.info("deploying pod #{pod_name} (#{spec.image})")
        ensure_network(spec.network)
        run(pod_name, spec)
      end

      # The runtime may not have it: a new runtime, or a network removed from outside. The service made it once, not
      # every pod that is created later.
      def ensure_network(name)
        return if name.to_s.empty? || @networks.exists?(name)

        MKItLogger.info("network #{name} is not in the runtime, creating it")
        @networks.create(name)
      end

      # logs why the container could not be created or started, then lets the step fail
      def run(pod_name, spec)
        @containers.run(spec)
      rescue Container::Error, Vault::Error => e
        MKItLogger.error("pod #{pod_name} (#{spec.image}) could not be started: #{e.message}#{status_of(e)}")
        raise
      end

      def status_of(error)
        error.respond_to?(:status) && !error.status.nil? ? " (status #{error.status})" : ''
      end
    end

    # Creates (and starts) the container of a pod. context: pod_name
    class CreatePodWorkflow < Definition
      include RunsPodContainer
      workflow_name 'create_pod'

      step :run_container, compensate: :remove_container do |ctx|
        run_pod_container(ctx['pod_name'])
      end

      def remove_container(ctx)
        @containers.remove(ctx['pod_name'])
      end

      # the pod never ran: say why (it shows as FAILED), `mkit start` creates it again
      def failed(ctx, error)
        Pod.find_by_name(ctx['pod_name'])&.update(creation_error: error.message)
      end
    end

    # The steps that take a pod out of service without cutting a request: it leaves the proxy but runs on
    # (drain_seconds of its service), then it is destroyed (with the time to exit its service allows). Shared by the
    # workflows that retire a pod (context: old_pod_id, service_id). Include it where the steps belong: they run in
    # the order in which they are declared.
    module RetiresPod
      def self.included(base)
        # the old one leaves the proxy but runs on (no drain: it goes straight to retire_old)
        base.step :drain_old, compensate: :undrain_old do |ctx|
          give_up_unless_wanted(ctx)
          old = Pod.find_by(id: ctx['old_pod_id'])
          old.drain if old&.drain_seconds&.positive?
        end

        base.step :wait_drain do |ctx|
          seconds = Pod.find_by(id: ctx['old_pod_id'])&.drain_seconds.to_i
          pause(seconds) if seconds.positive?
        end

        base.step :retire_old do |ctx|
          give_up_unless_wanted(ctx)
          Pod.find_by(id: ctx['old_pod_id'])&.destroy
        end
      end

      def undrain_old(ctx)
        Pod.find_by(id: ctx['old_pod_id'])&.undrain
      end

      private

      # a service that was stopped (or removed) while the workflow ran must not get a pod up, nor lose one: the
      # workflow is undone and goes on when the service starts. The block undoes what the step did.
      def give_up_unless_wanted(ctx)
        return if Service.find_by(id: ctx['service_id'])&.wanted_running?

        yield if block_given?
        raise Cancel, 'the service is not wanted running'
      end
    end

    # Replaces one pod of a rollout: starts the new one, waits until it is ready, then retires the old one and
    # asks for the next replacement. The old one first stops being sent traffic and keeps serving what it already
    # had (drain_seconds of its service), so a request in progress is not cut. If the new pod does not become
    # ready (or its container fails) the new pod is discarded and the old one keeps serving: the rollout stops there.
    # context: pod_name (the new pod), old_pod_id, service_id
    class ReplacePodWorkflow < Definition
      include RunsPodContainer
      workflow_name 'replace_pod'

      # settings: mkit.workflow.ready_timeout is how long the new pod has to become ready
      def initialize(containers: Container::Registry.api.containers, networks: Container::Registry.api.networks,
                     settings: Workflow.settings)
        super(containers: containers, networks: networks)
        @ready_timeout = settings.dig('ready_timeout')
      end

      # a new pod that is gone cannot replace the old one: the step fails and the old pod keeps serving
      step :run_container, compensate: :discard_new_pod do |ctx|
        give_up_unless_wanted(ctx) { discard_new_pod(ctx) } # nothing to undo yet: this step did not finish
        raise Container::Error, "pod #{ctx['pod_name']} no longer exists" unless run_pod_container(ctx['pod_name'])
      end

      # parks until the new pod is ready (it may be already)
      step :wait_ready do |ctx|
        pod = Pod.find_by_name(ctx['pod_name'])
        wait_for(:pod_ready, pod.id, timeout: @ready_timeout) unless pod&.ready?
      end

      include RetiresPod

      step :next_replacement do |ctx|
        MkitJob.publish(topic: :rollout_next, service_id: ctx['service_id'])
      end

      def discard_new_pod(ctx)
        MKItLogger.warn("rollout: pod #{ctx['pod_name']} did not come up, keeping the old pod")
        Pod.find_by_name(ctx['pod_name'])&.destroy
      end

    end

    # Takes a pod out of service for good, with no pod to take its place (the service has more than it needs): the
    # service stops sending it traffic, waits what it had in progress, destroys it, and asks for the next one.
    # context: old_pod_id, service_id
    class RetirePodWorkflow < Definition
      include RetiresPod
      workflow_name 'retire_pod'

      step :next_retirement do |ctx|
        MkitJob.publish(topic: :rollout_next, service_id: ctx['service_id'])
      end
    end

    # Stops the container of a pod (it has the time its service allows to exit), then removes it; an error does not
    # stop the pod from being destroyed. context: pod_name, termination_grace_seconds (optional: the runtime's own)
    class DestroyPodWorkflow < Definition
      workflow_name 'destroy_pod'

      def initialize(containers: Container::Registry.api.containers)
        super()
        @containers = containers
      end

      step :stop_container do |ctx|
        grace = ctx['termination_grace_seconds']
        grace.nil? ? @containers.stop(ctx['pod_name']) : @containers.stop(ctx['pod_name'], timeout: grace)
      rescue Container::Error => e
        MKItLogger.warn("could not stop the container of pod #{ctx['pod_name']}: #{e.message}")
      end

      step :remove_container do |ctx|
        @containers.remove(ctx['pod_name'])
      rescue Container::Error => e
        MKItLogger.warn("could not remove the container of pod #{ctx['pod_name']}: #{e.message}")
      end
    end
  end
end
