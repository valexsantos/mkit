require 'async/dns'
require 'async/dns/system'
require 'mkit/mkit_interface'
require 'mkit/dns_stats'
require 'ipaddr'

# INTERFACES = [
#   [:udp, "127.0.0.20", 53],
#   [:tcp, "127.0.0.20", 53],
# ]
# @resolver = RubyDNS::Resolver.new(
#   [:udp, "192.168.4.254", 53],
#   [:tcp, "192.168.4.254", 53]
# )
# 
# # Use upstream DNS for name resolution.
UPSTREAM = RubyDNS::Resolver.new([
   [:udp, "8.8.8.8", 53],
   [:tcp, "8.8.8.8", 53]
 ])

Name = Resolv::DNS::Name
IN = Resolv::DNS::Resource::IN

module MKIt
  class DNS < Async::DNS::Server
    FAILED = [Resolv::DNS::RCode::ServFail, Resolv::DNS::RCode::Refused].freeze

    def initialize(stats: MKIt::System[:dns_stats])
      @stats = stats
      addr = MKIt::Interface.ip
      listen_addr = [
        [:udp, addr, 53],
        [:tcp, addr, 53],
      ]
      super(listen_addr)
      # the pool of MKIt is always a /24 (load_default_configs), and it does not change while the daemon runs
      @network = IPAddr.new(addr).mask(24)
      @logger.info!
      @resolver = RubyDNS::Resolver.new(Async::DNS::System.nameservers)
    end
    def process(name, resource_class, transaction)
      type = MKIt::DnsStats.type_name(resource_class)
      ip = reverse_ip(name) if resource_class == IN::PTR
      return @stats.record(type, reverse(ip, transaction)) if ip

      host = DnsHost.find_by_name(name)
      return forward(type, transaction) if host.nil?

      @stats.record(type, answer(host, resource_class, transaction))
    end

    # what it has answered, as DnsStats::RESULTS says
    def answer(host, resource_class, transaction)
      if resource_class == Resolv::DNS::Resource::IN::A
        transaction.respond!(IPAddr.new(host.ip).to_s)
        :answered
      else
        # The name is there, with no record of this type (AAAA: there is no IPv6): NOERROR and no answer, so the
        # client goes on with the A. NXDOMAIN would say the whole name does not exist, and ::ffff:10.x (what AAAA used
        # to answer) is an IPv6 address a client such as Java takes and cannot use.
        transaction.fail!(:NoError)
        :nodata
      end
    end

    # The resolver of the system does not say it failed: Async::DNS answers SERVFAIL (or REFUSED) in its place
    def forward(type, transaction)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      transaction.passthrough!(@resolver)
      @stats.record(type, forwarded?(transaction) ? :forwarded : :failed, seconds: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
    end

    def forwarded?(transaction)
      !FAILED.include?(transaction.response.rcode)
    end

    # The IPv4 behind a PTR query of an address in the network of MKit, nil for anything else (the LAN and the public
    # ones still go to the system resolver). These are answered here: forwarding them took seconds (7s measured).
    def reverse_ip(name)
      octets = name.to_s.match(/\A(\d+)\.(\d+)\.(\d+)\.(\d+)\.in-addr\.arpa\.?\z/i)&.captures
      ip = IPAddr.new(octets.reverse.join('.')) if octets
      ip.to_s if ip && @network.include?(ip)
    rescue IPAddr::InvalidAddressError
      nil
    end

    def reverse(ip, transaction)
      host = DnsHost.find_by(ip: ip)
      if host
        transaction.respond!(Name.create("#{host.name}."))
        :answered
      else
        transaction.fail!(:NXDomain)
        :nxdomain
      end
    end
  end
end


