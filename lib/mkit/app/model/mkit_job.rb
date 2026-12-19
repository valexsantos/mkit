
require 'mkit/app/helpers/erb_helper'
require 'mkit/app/model/service'
require 'mkit/status'

class MkitJob < ActiveRecord::Base
  before_destroy :clean_up
  after_commit :announce, on: :create

  STATUS = %w{READY PROCESSING FAILED}

  # The jobs of a service run one at a time, in the order they were published; the services do not wait for each
  # other. What belongs to no service (no service_id) is one more line. A job is claimed (PROCESSING) only if it is
  # the oldest of its service that is waiting and none of that service is being processed.
  LINE = "COALESCE(%s.service_id, '')"
  BUSY = "NOT EXISTS (SELECT 1 FROM mkit_jobs busy WHERE busy.status = 'PROCESSING' AND #{LINE % 'busy'} = %s)"
  OLDEST = "mkit_jobs.id = (SELECT MIN(older.id) FROM mkit_jobs older WHERE older.status = 'READY' AND " \
           "#{LINE % 'older'} = #{LINE % 'mkit_jobs'})"

  # The next job to run, already marked PROCESSING; nil when there is none that can run now. Safe to call from
  # several threads: the claim is one conditional update, and the one that loses it looks again.
  def self.claim
    loop do
      candidate = next_candidate
      return nil if candidate.nil?
      return candidate if candidate.claim!
    end
  end

  def self.next_candidate
    where(status: 'READY').where(OLDEST)
                          .where(format(BUSY, "#{LINE % 'mkit_jobs'}"))
                          .order(:id).first
  end

  # What is told when a job is published (the job manager wakes up): a block. `on_published(nil)`: nobody listens.
  def self.on_published(none = false, &listener)
    @listener = none.nil? ? nil : listener
  end

  def self.listener
    @listener
  end

  # The jobs that were being processed and nobody is running are not lost: they go back to the queue, counting the
  # attempt, and a job that already came back `max` times is given up (it may be what kills the daemon).
  # At startup that is every one of them; later, `except` are the ids the daemon is running now, and `before` leaves
  # alone the ones claimed since (they are not yet among those).
  def self.recover_interrupted(max: 3, except: [], before: nil)
    orphans = where(status: 'PROCESSING')
    orphans = orphans.where.not(id: except.to_a) unless except.empty?
    orphans = orphans.where('updated_at < ?', before) if before
    orphans.to_a.each do |job|
      attempts = job.retries.to_i + 1
      job.update!(retries: attempts.to_s, status: attempts > max ? 'FAILED' : 'READY')
    end.size
  end

  # one conditional update: false when another thread took it, or its service got busy, in the meantime
  def claim!
    busy = format(BUSY, self.class.connection.quote(service_id.to_s))
    claimed = self.class.where(id: id, status: 'READY').where(busy)
                  .update_all(status: 'PROCESSING', updated_at: Time.now)
    claimed == 1 && reload
  end

  # a job of this topic for this service waits or is being processed (so another one is not needed)
  def self.pending?(topic, service_id)
    where(topic: topic.to_s, service_id: service_id, status: %w[READY PROCESSING]).exists?
  end

  # The old pods of the replacements and retirements of a service that wait or are being started: the workflow that
  # takes the pod out does not exist yet, but the pod is already leaving (see WorkflowRun.leaving_pod_ids).
  def self.leaving_pod_ids(service_id)
    where(topic: %w[replace_pod_saga retire_pod_saga], service_id: service_id, status: %w[READY PROCESSING])
      .map { |job| job.data['old_pod_id'] }.compact
  end

  def self.publish(*args)
    job = MkitJob.new(args[0])
    job.status = 'READY'
    job.save
    job
  end

  # The job could not run now (the runtime is away): it waits in the queue as it was, without counting an attempt.
  def back!
    update!(status: 'READY', updated_at: Time.now)
  end

  def error!
    self.status='FAILED'
    self.save
  end

  def data=(opt={})
    self.payload=opt.to_json
  end

  # a job may carry no data (e.g. rollout_next only needs its service)
  def data
    self.payload.to_s.empty? ? {} : JSON.parse(self.payload)
  end

  def done!
    self.destroy
  end

  def clean_up
  end

  private

  # once the job is saved for good (after the transaction that published it), a listener that fails must not
  # make the publication fail
  def announce
    self.class.listener&.call
  rescue StandardError => e
    MKItLogger.error("listener of the new jobs failed: #{e.message}")
  end

end
