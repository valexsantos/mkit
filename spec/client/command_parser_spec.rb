# frozen_string_literal: true

require 'spec_helper'
require 'mkit/client/command_parser'

describe CommandParser do
  let(:parser) { described_class.new }

  describe 'rm-pod' do
    it 'deletes the pod of the service' do
      parsed = parser.parse(%w[rm-pod web 42f0ab12cd34])
      assert_equal :delete, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/pods/<%=pod_id%>', parsed[:request][:uri]
      assert_equal({ id: 'web', pod_id: '42f0ab12cd34' }, parsed[:data])
      assert_nil parsed[:request][:params]
    end

    it 'removes it gracefully unless --kill is given (the server reads graceful=false)' do
      parsed = parser.parse(%w[rm-pod web 42f0ab12cd34 --kill])
      assert_equal [:graceful], parsed[:request][:params]
      assert_equal({ id: 'web', pod_id: '42f0ab12cd34', graceful: 'false' }, parsed[:data])
    end

    it 'takes -k as --kill' do
      parsed = parser.parse(%w[rm-pod web 42f0ab12cd34 -k])
      assert_equal({ id: 'web', pod_id: '42f0ab12cd34', graceful: 'false' }, parsed[:data])
    end

    it 'takes --kill before the names too' do
      parsed = parser.parse(%w[rm-pod --kill web 42f0ab12cd34])
      assert_equal({ id: 'web', pod_id: '42f0ab12cd34', graceful: 'false' }, parsed[:data])
    end

    it 'needs the pod: it never falls back to removing the service' do
      assert_raises(InvalidParametersException) { parser.parse(%w[rm-pod web]) }
    end
  end

  describe 'scale' do
    it 'puts the number of pods of the service' do
      parsed = parser.parse(%w[scale web 4])
      assert_equal :put, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/scale/<%=replicas%>', parsed[:request][:uri]
      assert_equal({ id: 'web', replicas: '4' }, parsed[:data])
    end

    it 'needs the service and the number' do
      assert_raises(InvalidParametersException) { parser.parse(%w[scale web]) }
      assert_raises(InvalidParametersException) { parser.parse(%w[scale]) }
    end
  end
end
