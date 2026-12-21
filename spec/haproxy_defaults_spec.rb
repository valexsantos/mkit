# frozen_string_literal: true

require 'spec_helper'

# what the defaults file of MKIt gives to every service: the two sets of defaults a frontend and a backend choose by their mode
describe 'haproxy/0000_defaults.cfg' do
  let(:text) { File.read(File.expand_path('../lib/mkit/app/templates/haproxy/0000_defaults.cfg', __dir__)) }

  def section(name)
    text[/^defaults #{name}\n(.*?)(?=^\S)/m, 1]
  end

  it 'has defaults for http and for tcp' do
    assert_match(/^\s*mode http$/, section('mkit-http'))
    assert_match(/^\s*mode tcp$/, section('mkit-tcp'))
  end

  it 'logs the requests of http and the connections of tcp' do
    assert_match(/^\s*option httplog$/, section('mkit-http'))
    assert_match(/^\s*option tcplog$/, section('mkit-tcp'))
  end

  it 'lets an idle tcp connection live (a database session is idle for long) and keeps it alive at the system' do
    tcp = section('mkit-tcp')
    assert_match(/^\s*timeout client 1h$/, tcp)
    assert_match(/^\s*timeout server 1h$/, tcp)
    assert_match(/^\s*option clitcpka$/, tcp)
    assert_match(/^\s*option srvtcpka$/, tcp)
  end

  it 'lets a connection that became a tunnel (a websocket) live in http' do
    assert_match(/^\s*timeout tunnel 1h$/, section('mkit-http'))
  end

  it 'takes a server of http out of the way when its port stops answering, and does not probe the ones of tcp' do
    assert_match(/^\s*default-server check inter 3s fall 3 rise 2$/, section('mkit-http'))
    refute_match(/default-server check/, section('mkit-tcp'))
    assert_match(/^\s*default-server inter 3s fall 3 rise 2$/, section('mkit-tcp'))
  end

  it 'tries another server when one fails to connect' do
    assert_match(/^\s*option redispatch$/, section('mkit-http'))
    assert_match(/^\s*option redispatch$/, section('mkit-tcp'))
  end

  it 'does not put a stats page, with a password everybody has, in the port of every service' do
    refute_match(/stats auth|someuser/, text)
    refute_match(/stats enable/, section('mkit-http'))
    assert_match(/^frontend mkit-stats from mkit-http\n\s+bind 127\.0\.0\.1:\d+/, text)
  end

  it 'logs to syslog, where the system keeps what HAProxy says, and never as an emergency (systemd broadcasts it to every terminal)' do
    assert_match(%r{^\s*log /dev/log local0 info err$}, text)
    refute_match(/127\.0\.0\.1\s+local2/, text)
  end
end
