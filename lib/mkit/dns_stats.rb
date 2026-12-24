# frozen_string_literal: true

require 'resolv'

module MKIt
  # What the DNS of MKit has answered since the daemon started, for /metrics: how many queries by type and by what was
  # done with them, and how long the ones it forwards to the resolver of the system took (the ones that wait for
  # somebody else). Kept in memory, as the windows of the autoscaler are: it begins again with the daemon.
  class DnsStats
    IN = Resolv::DNS::Resource::IN
    # not every type there is: a name of the network of a pod can ask for anything, and a label per type would grow
    TYPES = { IN::A => 'A', IN::AAAA => 'AAAA', IN::PTR => 'PTR' }.freeze
    # answered: it had the record; nodata: the name is a service, the type has no record; nxdomain: no host has the
    # address; forwarded: the resolver of the system answered; failed: it did not
    RESULTS = %w[answered nodata nxdomain forwarded failed].freeze
    # seconds; what takes seconds (a resolver that does not answer) is what this is for
    BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10].freeze

    Snapshot = Struct.new(:queries, :forward, keyword_init: true)
    Forward = Struct.new(:buckets, :seconds, :observed, keyword_init: true)

    def self.type_name(resource_class)
      TYPES.fetch(resource_class, 'other')
    end

    def initialize
      @lock = Mutex.new
      @queries = Hash.new(0)
      @buckets = Array.new(BUCKETS.size, 0)
      @sum = 0.0
      @count = 0
    end

    # seconds: how long it waited for the resolver, only for what it forwarded
    def record(type, result, seconds: nil)
      @lock.synchronize do
        @queries[[type, result.to_s]] += 1
        observe(seconds) if seconds
      end
    end

    # what has been counted: queries { [type, result] => n } and forward, the histogram of the wait (buckets as
    # [upper bound, queries up to it], the ones above the last only in count)
    def snapshot
      @lock.synchronize do
        Snapshot.new(queries: @queries.dup,
                     forward: Forward.new(buckets: BUCKETS.zip(@buckets), seconds: @sum, observed: @count))
      end
    end

    private

    def observe(seconds)
      index = BUCKETS.index { |bound| seconds <= bound }
      (index...BUCKETS.size).each { |i| @buckets[i] += 1 } if index
      @sum += seconds
      @count += 1
    end
  end
end
