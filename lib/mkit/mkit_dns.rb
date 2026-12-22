require 'async/dns'
require 'async/dns/system'
require 'mkit/mkit_interface'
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
    def initialize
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
      ip = reverse_ip(name) if resource_class == IN::PTR
      return reverse(ip, transaction) if ip
      host = DnsHost.find_by_name(name)
      if host.nil?
        transaction.passthrough!(@resolver)
      else
        if resource_class == Resolv::DNS::Resource::IN::A
          transaction.respond!(IPAddr.new(host.ip).to_s)
        else
          # The name is there, with no record of this type (AAAA: there is no IPv6): NOERROR and no answer, so the
          # client goes on with the A. NXDOMAIN would say the whole name does not exist, and ::ffff:10.x (what AAAA used
          # to answer) is an IPv6 address a client such as Java takes and cannot use.
          transaction.fail!(:NoError)
        end
      end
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
      host ? transaction.respond!(Name.create("#{host.name}.")) : transaction.fail!(:NXDomain)
    end
  end
end


