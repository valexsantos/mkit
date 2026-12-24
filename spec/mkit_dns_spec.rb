# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'rubydns'

# the app classes the server needs to load (the DNS only asks for a DnsHost)
class DnsHost; end unless defined?(DnsHost)
require 'mkit/mkit_dns'
require 'mkit/dns_stats'

# The answers of the DNS of MKIt for the names of its services. A name that is there answers NOERROR to every type it has
# no record of (NODATA): NXDOMAIN says the whole name does not exist, and a resolver that cached it would lose the A.
describe MKIt::DNS do
  let(:stats) { MKIt::DnsStats.new }
  let(:dns) { described_class.allocate.tap { |server| server.instance_variable_set(:@stats, stats) } }
  let(:transaction) { mock('transaction') }
  let(:queries) { stats.snapshot.queries }

  before { DnsHost.stubs(:find_by_name).with('web.internal').returns(stub(ip: '10.89.0.4')) }

  it 'answers the address of a service for A' do
    transaction.expects(:respond!).with('10.89.0.4')

    dns.process('web.internal', Resolv::DNS::Resource::IN::A, transaction)
  end

  # Java asks for the IPv6 first and takes ::ffff:10.89.0.4 (what the answer used to be) as an address it can use
  it 'has no IPv6 address for AAAA: NOERROR with no answer, so the client goes on with the A' do
    transaction.expects(:fail!).with(:NoError)
    transaction.expects(:respond!).never

    dns.process('web.internal', Resolv::DNS::Resource::IN::AAAA, transaction)
  end

  it 'has no record of any other type either, and says the name exists' do
    transaction.expects(:fail!).with(:NoError)

    dns.process('web.internal', Resolv::DNS::Resource::IN::TXT, transaction)
  end

  it 'asks the resolver of the system for a name that is not a service' do
    DnsHost.stubs(:find_by_name).with('example.org').returns(nil)
    resolver = Object.new
    dns.instance_variable_set(:@resolver, resolver)
    transaction.expects(:passthrough!).with(resolver)
    transaction.stubs(:response).returns(stub(rcode: Resolv::DNS::RCode::NoError))

    dns.process('example.org', Resolv::DNS::Resource::IN::A, transaction)
  end

  describe 'what it counts' do
    let(:resolver) { Object.new }

    before { dns.instance_variable_set(:@resolver, resolver) }

    it 'counts the answers by type' do
      transaction.stubs(:respond!)
      transaction.stubs(:fail!)

      dns.process('web.internal', Resolv::DNS::Resource::IN::A, transaction)
      dns.process('web.internal', Resolv::DNS::Resource::IN::AAAA, transaction)
      dns.process('web.internal', Resolv::DNS::Resource::IN::TXT, transaction)

      assert_equal({ %w[A answered] => 1, %w[AAAA nodata] => 1, %w[other nodata] => 1 }, queries)
      assert_equal 0, stats.snapshot.forward.observed
    end

    it 'counts what it forwarded, and how long the resolver took' do
      DnsHost.stubs(:find_by_name).with('example.org').returns(nil)
      transaction.stubs(:passthrough!)
      transaction.stubs(:response).returns(stub(rcode: Resolv::DNS::RCode::NXDomain))

      dns.process('example.org', Resolv::DNS::Resource::IN::A, transaction)

      assert_equal({ %w[A forwarded] => 1 }, queries) # NXDOMAIN of the resolver is an answer
      assert_equal 1, stats.snapshot.forward.observed
    end

    it 'counts it as failed when the resolver did not answer (Async::DNS says SERVFAIL for it)' do
      DnsHost.stubs(:find_by_name).with('example.org').returns(nil)
      transaction.stubs(:passthrough!)
      transaction.stubs(:response).returns(stub(rcode: Resolv::DNS::RCode::ServFail))

      dns.process('example.org', Resolv::DNS::Resource::IN::A, transaction)

      assert_equal({ %w[A failed] => 1 }, queries)
      assert_equal 1, stats.snapshot.forward.observed
    end

    it 'counts the PTR of the network as answered or NXDOMAIN, and the wait only of what it forwards' do
      dns.instance_variable_set(:@network, IPAddr.new('10.210.198.0/24'))
      DnsHost.stubs(:find_by).with(ip: '10.210.198.7').returns(stub(name: 'web.internal'))
      DnsHost.stubs(:find_by).with(ip: '10.210.198.9').returns(nil)
      transaction.stubs(:respond!)
      transaction.stubs(:fail!)

      dns.process('7.198.210.10.in-addr.arpa.', Resolv::DNS::Resource::IN::PTR, transaction)
      dns.process('9.198.210.10.in-addr.arpa.', Resolv::DNS::Resource::IN::PTR, transaction)

      assert_equal({ %w[PTR answered] => 1, %w[PTR nxdomain] => 1 }, queries)
      assert_equal 0, stats.snapshot.forward.observed
    end
  end

  # The PTR of an address of the network of MKit is answered here; the system resolver took seconds for them
  describe 'reverse lookup (PTR)' do
    let(:ptr) { Resolv::DNS::Resource::IN::PTR }

    before { dns.instance_variable_set(:@network, IPAddr.new('10.210.198.0/24')) }

    it 'answers the name of the host that has the address' do
      DnsHost.stubs(:find_by).with(ip: '10.210.198.7').returns(stub(name: 'web.internal'))
      transaction.expects(:respond!).with(Resolv::DNS::Name.create('web.internal.'))

      dns.process('7.198.210.10.in-addr.arpa.', ptr, transaction)
    end

    it 'says NXDOMAIN for an address of the network that no host has' do
      DnsHost.stubs(:find_by).with(ip: '10.210.198.9').returns(nil)
      transaction.expects(:fail!).with(:NXDomain)

      dns.process('9.198.210.10.in-addr.arpa', ptr, transaction)
    end

    it 'leaves the other addresses (LAN, public) to the resolver of the system' do
      resolver = Object.new
      dns.instance_variable_set(:@resolver, resolver)
      DnsHost.stubs(:find_by_name).returns(nil)
      transaction.expects(:passthrough!).with(resolver).times(3)
      transaction.stubs(:response).returns(stub(rcode: Resolv::DNS::RCode::NoError))

      %w[5.1.168.192 8.8.8.8 1.0.210.10].each do |ip|
        dns.process("#{ip}.in-addr.arpa.", ptr, transaction)
      end
    end

    it 'leaves a malformed name to the resolver of the system' do
      resolver = Object.new
      dns.instance_variable_set(:@resolver, resolver)
      DnsHost.stubs(:find_by_name).returns(nil)
      transaction.expects(:passthrough!).with(resolver)
      transaction.stubs(:response).returns(stub(rcode: Resolv::DNS::RCode::NoError))

      dns.process('999.198.210.10.in-addr.arpa.', ptr, transaction)
    end
  end
end
