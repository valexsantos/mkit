require 'mkit/app/model/mkit_job'
require 'mkit/jobs'
require 'mkit/ticker'
require 'mkit/utils'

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

    def initialize(settings: MKIt::Jobs.settings)
      @workers = {}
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

    # looks at the queue now (every thread: the ones with nothing to do go back to sleep)
    def wake
      @tickers.each(&:wake)
    end

    private

    # until nothing can run now
    def run_waiting
      while (job = MkitJob.claim)
        process(job)
      end
    end

    def process(job)
      workers = @workers[job.topic]
      if workers.nil?
        MKItLogger.warn("no workers found for topic '#{job.topic}'")
      else
        workers.each { |worker| worker.do_the(job) }
      end
      job.done!
    rescue SystemExit, SignalException
      raise
    rescue Exception => e # rubocop:disable Lint/RescueException
      job.error!
      MKItLogger.error e, e.message, e.backtrace.join("\n")
    end
  end
end
