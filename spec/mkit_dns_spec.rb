# frozen_string_literal: true

require 'spec_helper'
require 'support/logger'
require 'rubydns'

# the app classes the server needs to load (the DNS only asks for a DnsHost)
class DnsHost; end unless defined?(DnsHost)
require 'mkit/mkit_dns'

# The answers of the DNS of MKIt for the names of its services. A name that is there answers NOERROR to every type it has
# no record of (NODATA): NXDOMAIN says the whole name does not exist, and a resolver that cached it would lose the A.
describe MKIt::DNS do
  let(:dns) { described_class.allocate }
  let(:transaction) { mock('transaction') }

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

    dns.process('example.org', Resolv::DNS::Resource::IN::A, transaction)
  end
end
