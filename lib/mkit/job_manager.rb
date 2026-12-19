require 'mkit/app/model/mkit_job'
require 'mkit/jobs'
require 'mkit/ticker'
require 'mkit/utils'
require 'mkit/container/errors'
require 'set'

module MKIt
  # Runs the jobs of the queue (MkitJob), which is how the daemon does what takes time (see docs/architecture.md).
  #
  #  - The jobs of a service run one at a time, in the order they were published; those of different services run
  #    together, up to `mkit.jobs.threads` (see MkitJob.claim).
  #  - Each thread is a Ticker: it looks at the queue every `mkit.jobs.interval` seconds and, above all, when a job is
  #    published (MkitJob.on_published wakes it), so a job does not wait for the interval. A thread that dies is
  #    seen in the health of the daemon, and an error in a tick does not end it.
  class JobManager
    attr_reader :tickers

    # tries to write the outcome of a job, and the pause between them (it grows with each one)
    SETTLE_ATTEMPTS = 8
    SETTLE_PAUSE = 0.25

    # ready: says whether the daemon can do its work (the runtime is there and the pods are in line with it); while it
    #   is not, no job is taken from the queue, and the jobs that are there wait, in order. Every job needs the pods.
    # on_runtime_down: told when a job found the runtime away (so that it is probed now)
    def initialize(settings: MKIt::Jobs.settings, ready: -> { true }, on_runtime_down: -> {})
      @ready = ready
      @on_runtime_down = on_runtime_down
      @workers = {}
      @running = Set.new
      @mutex = Mutex.new
      @tickers = Array.new(settings.dig('threads')) do |index|
        Ticker.new(name: "job manager #{index + 1}", interval: settings.dig('interval')) { run_waiting }
      end
    end

    def register_worker(worker, topics)
      topics.each { |topic|
        @workers[topic] ||= []
        MKItLogger.info("register #{worker.class} for topic #{topic}")
        @workers[topic] << worker
      }
    end

    def start
      MKItLogger.info('starting job manager')
      recovered = MkitJob.recover_interrupted
      MKItLogger.warn("#{recovered} job(s) interrupted by the last stop are back in the queue") if recovered.positive?
      MkitJob.on_published { wake }
      @tickers.each(&:start)
    end

    def stop
      MkitJob.on_published(nil)
      @tickers.each(&:stop)
    end

    # the ids of the jobs this daemon is running now: a PROCESSING job that is not one of them is nobody's
    def running
      @mutex.synchronize { @running.dup }
    end

    # looks at the queue now (every thread: the ones with nothing to do go back to sleep)
    def wake
      @tickers.each(&:wake)
    end

    private

    # until nothing can run now
    def run_waiting
      while @ready.call && (job = MkitJob.claim)
        running_job(job) { process(job) }
      end
    end

    def running_job(job)
      @mutex.synchronize { @running << job.id }
      yield
    ensure
      @mutex.synchronize { @running.delete(job.id) }
    end

    def process(job)
      workers = @workers[job.topic]
      if workers.nil?
        MKItLogger.warn("no workers found for topic '#{job.topic}'")
      else
        workers.each { |worker| worker.do_the(job) }
      end
      settle { job.done! }
    rescue SystemExit, SignalException
      raise
    rescue Container::RuntimeDown => e
      # not a failure: it goes back, and runs when the daemon is ready again
      MKItLogger.warn("job #{job.id} <#{job.topic}> could not run, the runtime is away (#{e.message}); it waits")
      settle { job.back! }
      @on_runtime_down.call
    rescue Exception => e # rubocop:disable Lint/RescueException
      settle { job.error! }
      MKItLogger.error e, e.message, e.backtrace.join("\n")
    end

    # Writing the outcome of a job (done, failed) must not give up because the database is busy: a job left PROCESSING
    # holds its service for good (nothing else of it runs). The connection already waits (MKIt::Database); this is for
    # when that is not enough.
    def settle
      attempts = 0
      begin
        yield
      rescue ActiveRecord::ActiveRecordError => e
        attempts += 1
        raise if attempts >= SETTLE_ATTEMPTS

        MKItLogger.warn("could not write the outcome of a job (#{e.message}), trying again")
        sleep(SETTLE_PAUSE * attempts)
        retry
      end
    end
  end
end
