# frozen_string_literal: true

require 'mkit/container/registry'
require 'mkit/workflow/definition'

module MKIt
  module Workflow
    # Creates (and starts) the container of a pod. context: pod_name
    class CreatePodWorkflow < Definition
      workflow_name 'create_pod'

      def initialize(containers: Container::Registry.api.containers)
        super()
        @containers = containers
      end

      step :run_container, compensate: :remove_container do |ctx|
        pod_name = ctx['pod_name']
        spec = Pod.find_by_name(pod_name).container_spec
        MKItLogger.info("deploying pod #{pod_name} (#{spec.image})")
        run(pod_name, spec)
      end

      def remove_container(ctx)
        @containers.remove(ctx['pod_name'])
      end

      private

      # logs why the container could not be created or started, then lets the step fail
      def run(pod_name, spec)
        @containers.run(spec)
      rescue Container::Error => e
        MKItLogger.error("pod #{pod_name} (#{spec.image}) could not be started: #{e.message}#{status_of(e)}")
        raise
      end

      def status_of(error)
        error.status.nil? ? '' : " (status #{error.status})"
      end
    end

    # Removes the container of a pod; an error does not stop the pod from being destroyed. context: pod_name
    class DestroyPodWorkflow < Definition
      workflow_name 'destroy_pod'

      def initialize(containers: Container::Registry.api.containers)
        super()
        @containers = containers
      end

      step :remove_container do |ctx|
        @containers.remove(ctx['pod_name'])
      rescue Container::Error => e
        MKItLogger.warn("could not remove the container of pod #{ctx['pod_name']}: #{e.message}")
      end
    end
  end
end
