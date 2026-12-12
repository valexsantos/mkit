require 'mkit/app/model/lease'
require 'mkit/status'
require 'mkit/utils'
require 'mkit/exceptions'

require 'monitor'

class Pool < ActiveRecord::Base
  has_many :lease, dependent: :destroy

  # Taking an address is reading the leases that exist and writing a new one, and a lease is only seen by the others
  # when the transaction that creates the service commits: two services created together would take the same one.
  # What reserves an address (the whole creation of a service) runs inside this lock, one at a time. It may be
  # asked again from inside.
  RESERVATION = Monitor.new

  def self.reserving(&block)
    RESERVATION.synchronize(&block)
  end

  def check_status
    if status == MKIt::PoolStatus::EXAUSTED
      raise PoolExaustedException.new
    end
  end

  def next_lease_ip
    self.check_status
    ips = range.split('-')
    next_ip = ips[0]
    next_ip = next_ip.to_i
    ip_add = self.ip.split('.')
    while next_ip <= ips[1].to_i + 1 do
      if (lease.select{|l| l.ip == "#{ip_add[0]}.#{ip_add[1]}.#{ip_add[2]}.#{next_ip}"}.size == 0)
        break
      else
        next_ip+=1
      end
    end

    if next_ip > ips[1].to_i
      self.status = MKIt::PoolStatus::EXAUSTED
      self.save
      raise PoolExaustedException.new
    end
    "#{ip_add[0]}.#{ip_add[1]}.#{ip_add[2]}.#{next_ip}"
  end

  def request(service:, status:)
    self.class.reserving do
      lease_ip = next_lease_ip
      idx = lease_ip.split('.')[3]
      new_lease = Lease.new(
        pool: self,
        service: service,
        interface_name: "v#{MKIt::Utils.me}#{idx}",
        interface_type: 'tun',
        status: status,
        ip: lease_ip
      )
      new_lease.save
      new_lease
    end
  end

  def request_for(service)
     request(service: service, status:  MKIt::PoolStatus::IN_USE)
  end

  def reserve_for(service)
     request(service: service, status:  MKIt::PoolStatus::RESERVED)
  end
end

