# frozen_string_literal: true

require 'mkit/app/model/mkit_job'
require 'mkit/ticker'

module MKIt
  # Periodically puts back in the queue the jobs left PROCESSING that nobody is running: a job whose outcome could not
  # be written (the database stayed busy) or whose thread is gone holds its service for good, as nothing else of it
  # runs. The job manager does the same for the ones a stop left behind, once, at startup.
  #
  # A job counts as left when the job manager is not running it and it was claimed more than `grace` seconds ago (the
  # claim comes a moment before the manager notes the job). Like after a stop, the job runs again and the attempt is
  # counted: one that keeps coming back is given up (FAILED).
  class JobJanitor
    DEFAULT_INTERVAL = 60
    DEFAULT_GRACE = 60

    # manager: what knows the jobs being run (MKIt::JobManager#running)
    def initialize(manager:, interval: DEFAULT_INTERVAL, grace: DEFAULT_GRACE, clock: -> { Time.now })
      @manager = manager
      @interval = interval
      @grace = grace
      @clock = clock
    end

    def ticker
      @ticker ||= Ticker.new(name: 'job janitor', interval: @interval) { recover }
    end

    def start
      ticker.start
    end

    def stop
      ticker.stop
    end

    # returns how many jobs were put back
    def recover
      recovered = MkitJob.recover_interrupted(except: @manager.running, before: @clock.call - @grace)
      MKItLogger.warn("job janitor: #{recovered} job(s) left processing by nobody are back in the queue") if recovered.positive?
      recovered
    end
  end
end
