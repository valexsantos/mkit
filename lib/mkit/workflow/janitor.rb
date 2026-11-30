# frozen_string_literal: true

require 'mkit/app/model/workflow_run'
require 'mkit/ticker'

module MKIt
  module Workflow
    # Periodically removes the workflow runs that ended well (completed or compensated) and are older than
    # the retention. The failed ones stay: a compensation did not work and someone has to look at them.
    class Janitor
      DEFAULT_INTERVAL = 3600
      PURGEABLE = [WorkflowRun::COMPLETED, WorkflowRun::COMPENSATED].freeze

      # retention in seconds (mkit.workflow.retention_days in the configuration)
      def initialize(retention:, interval: DEFAULT_INTERVAL, clock: -> { Time.now })
        @retention = retention
        @interval = interval
        @clock = clock
      end

      def ticker
        @ticker ||= Ticker.new(name: 'workflow janitor', interval: @interval) { purge }
      end

      def start
        ticker.start
      end

      def stop
        ticker.stop
      end

      # returns how many runs were removed
      def purge
        removed = WorkflowRun.where(status: PURGEABLE).where('updated_at < ?', @clock.call - @retention).delete_all
        MKItLogger.info("workflow janitor removed #{removed} finished run(s)") if removed.positive?
        removed
      end
    end
  end
end
