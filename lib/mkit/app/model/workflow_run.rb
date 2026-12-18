# frozen_string_literal: true

require 'json'

# One execution of a workflow definition. The record is the whole state, so an execution survives a restart:
#  - RUNNING:      step_index is the next step to run
#  - WAITING:      step_index is the step that parked, waiting_for / wait_until say for what and until when
#  - RETRYING:     step_index is the step that failed and will run again at wait_until (attempts retries so far)
#  - COMPENSATING: step_index is the next step to undo (going down, -1 when there is none left)
#  - COMPLETED, COMPENSATED (rolled back) and FAILED (a compensation failed too) are final
class WorkflowRun < ActiveRecord::Base
  RUNNING = 'RUNNING'
  WAITING = 'WAITING'
  RETRYING = 'RETRYING'
  COMPENSATING = 'COMPENSATING'
  COMPLETED = 'COMPLETED'
  COMPENSATED = 'COMPENSATED'
  FAILED = 'FAILED'
  UNFINISHED = [RUNNING, COMPENSATING].freeze
  # every status but the final ones
  OPEN = [RUNNING, WAITING, RETRYING, COMPENSATING].freeze
  # the workflows that create the container of a pod, and the statuses in which it does not exist yet
  CONTAINER_CREATORS = %w[create_pod replace_pod].freeze
  CREATING = [RUNNING, RETRYING].freeze

  # true while a workflow is (still) creating the container of the pod, e.g. pulling its image
  def self.creating_pod?(pod_name)
    where(name: CONTAINER_CREATORS, status: CREATING).any? { |run| run.context['pod_name'] == pod_name }
  end

  # the workflows that take a pod out of the service
  LEAVING = %w[replace_pod retire_pod].freeze

  # the pods of a service that are leaving it: the old pod of the workflows that replace or retire it, while they run
  def self.leaving_pod_ids(service_id)
    where(name: LEAVING, service_id: service_id, status: OPEN).map { |run| run.context['old_pod_id'] }.compact
  end

  def context
    @context ||= payload.to_s.empty? ? {} : JSON.parse(payload)
  end

  def context=(hash)
    @context = hash.transform_keys(&:to_s)
    self.payload = @context.to_json
  end

  def reload(*)
    @context = nil
    super
  end

  # saves what the steps put in the context
  def save_context
    self.payload = context.to_json
    save
  end

  def finished?
    [COMPLETED, COMPENSATED, FAILED].include?(status)
  end
end
