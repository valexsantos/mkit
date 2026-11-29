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
