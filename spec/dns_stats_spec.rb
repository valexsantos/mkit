# frozen_string_literal: true

require 'spec_helper'
require 'mkit/dns_stats'

describe MKIt::DnsStats do
  let(:stats) { described_class.new }

  it 'names the types it counts apart, and the rest as other' do
    names = [Resolv::DNS::Resource::IN::A, Resolv::DNS::Resource::IN::AAAA, Resolv::DNS::Resource::IN::PTR,
             Resolv::DNS::Resource::IN::TXT].map { |type| described_class.type_name(type) }

    assert_equal %w[A AAAA PTR other], names
  end

  it 'counts the queries by type and result' do
    2.times { stats.record('A', :answered) }
    stats.record('AAAA', :nodata)

    assert_equal({ %w[A answered] => 2, %w[AAAA nodata] => 1 }, stats.snapshot.queries)
  end

  it 'has no wait until something is forwarded' do
    stats.record('A', :answered)

    assert_equal 0, stats.snapshot.forward.observed
  end

  it 'keeps the wait as a histogram: each bucket has the ones up to it, and what is above the last only counts' do
    [0.004, 0.2, 20].each { |seconds| stats.record('A', :forwarded, seconds: seconds) }
    forward = stats.snapshot.forward
    buckets = forward.buckets.to_h

    assert_equal 3, forward.observed
    assert_in_delta 20.204, forward.seconds, 0.0001
    assert_equal 1, buckets[0.005]
    assert_equal 1, buckets[0.1]
    assert_equal 2, buckets[0.25]
    assert_equal 2, buckets[10]
  end

  it 'gives a copy: what it says does not change under whoever reads it' do
    stats.record('A', :answered)
    seen = stats.snapshot.queries
    stats.record('A', :answered)

    assert_equal 1, seen[%w[A answered]]
  end

  it 'counts from several threads without losing any' do
    10.times.map { Thread.new { 100.times { stats.record('A', :answered, seconds: 0.01) } } }.each(&:join)

    assert_equal 1000, stats.snapshot.queries[%w[A answered]]
    assert_equal 1000, stats.snapshot.forward.observed
  end
end
