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

  describe 'tag and untag' do
    it 'puts the tags to add, as the server reads them' do
      parsed = parser.parse(%w[tag web load-test,kafka])

      assert_equal :put, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/tags', parsed[:request][:uri]
      assert_equal [:add], parsed[:request][:params]
      assert_equal({ id: 'web', add: 'load-test,kafka' }, parsed[:data])
    end

    it 'puts the tags to remove' do
      parsed = parser.parse(%w[untag web kafka])

      assert_equal [:remove], parsed[:request][:params]
      assert_equal({ id: 'web', remove: 'kafka' }, parsed[:data])
    end

    it 'needs the tags' do
      assert_raises(InvalidParametersException) { parser.parse(%w[tag web]) }
    end

    it 'lists the services with the tags, for ps and for status' do
      %w[ps status].each do |cmd|
        parsed = parser.parse([cmd, '--tag', 'a,b'])

        assert_equal [:tag], parsed[:request][:params]
        assert_equal({ tag: 'a,b' }, parsed[:data])
      end
    end

    it 'lists a service without the filter' do
      parsed = parser.parse(%w[ps web])

      assert_nil parsed[:request][:params]
      assert_equal({ id: 'web' }, parsed[:data])
    end
  end

  describe 'start, stop, restart and rm by tag' do
    it 'take a service as always' do
      parsed = parser.parse(%w[stop web])

      assert_equal :put, parsed[:request][:verb].to_sym
      assert_equal({ id: 'web' }, parsed[:data])
    end

    it 'take --tag instead of a service, and -y or --yes' do
      %w[-y --yes].each do |yes|
        parsed = parser.parse(['rm', '--tag', 'load-test,kafka', yes])

        assert_equal :delete, parsed[:request][:verb].to_sym
        assert_equal({ tag: 'load-test,kafka', yes: 'true' }, parsed[:data])
      end
    end

    it 'start has no -y: it asks nothing' do
      assert_equal({ tag: 'a' }, parser.parse(%w[start --tag a])[:data])
    end
  end

  describe 'scale' do
    it 'puts the number of pods of the service' do
      parsed = parser.parse(%w[scale web 4])
      assert_equal :put, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/scale', parsed[:request][:uri]
      assert_equal({ id: 'web', replicas: '4' }, parsed[:data])
      assert_equal [:replicas], parsed[:request][:params]
    end

    it 'puts only the bounds, and never reads the value of an option as the number of pods' do
      parsed = parser.parse(%w[scale web --min 2 --max 6])
      assert_equal({ id: 'web', min_replicas: '2', max_replicas: '6' }, parsed[:data])
      assert_equal %i[min_replicas max_replicas].sort, parsed[:request][:params].sort
    end

    it 'puts the number with a bound after it' do
      parsed = parser.parse(%w[scale web 6 --max 6])
      assert_equal({ id: 'web', replicas: '6', max_replicas: '6' }, parsed[:data])
    end

    it 'takes the options before the number too' do
      parsed = parser.parse(%w[scale web --max 6 6])
      assert_equal({ id: 'web', replicas: '6', max_replicas: '6' }, parsed[:data])
    end

    it 'needs the service' do
      assert_raises(InvalidParametersException) { parser.parse(%w[scale]) }
    end

    it 'leaves it to the server to refuse a request that has neither the number nor a bound' do
      assert_equal({ id: 'web' }, parser.parse(%w[scale web])[:data])
    end
  end

  describe 'hpa' do
    it 'turns the autoscaler of a service on' do
      parsed = parser.parse(%w[hpa on web])
      assert_equal :put, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/hpa/on', parsed[:request][:uri]
      assert_equal({ id: 'web' }, parsed[:data])
    end

    it 'turns it off' do
      parsed = parser.parse(%w[hpa off web])
      assert_equal '/services/<%=id%>/hpa/off', parsed[:request][:uri]
    end

    it 'asks for its status' do
      parsed = parser.parse(%w[hpa status web])
      assert_equal :get, parsed[:request][:verb].to_sym
      assert_equal '/services/<%=id%>/hpa', parsed[:request][:uri]
    end

    it 'needs the service, and one of on, off and status' do
      assert_raises(InvalidParametersException) { parser.parse(%w[hpa on]) }
      assert_raises(InvalidParametersException) { parser.parse(%w[hpa web]) }
    end
  end

  describe 'vault' do
    it 'takes the reference of set, get, ls and rm' do
      %w[set get ls rm].each do |verb|
        parsed = parser.parse(['vault', verb, 'vault://mkit/secret/db#PASS'])

        assert_equal verb, parsed[:request][:verb]
        assert_equal 'vault://mkit/secret/db#PASS', parsed[:data][:ref]
      end
    end

    it 'shows the value only with --show' do
      assert_equal 'true', parser.parse(%w[vault get vault://mkit/secret/db#PASS --show])[:data][:show]
      assert_nil parser.parse(%w[vault get vault://mkit/secret/db#PASS])[:data][:show]
    end

    it 'takes the name of the vault, and a secret that is optional, in test' do
      assert_equal({ name: 'mkit' }, parser.parse(%w[vault test mkit])[:data])
      assert_equal 'vault://mkit/secret/db', parser.parse(%w[vault test mkit vault://mkit/secret/db])[:data][:ref]
    end

    it 'needs the reference, and a known form' do
      assert_raises(InvalidParametersException) { parser.parse(%w[vault set]) }
      assert_raises(InvalidParametersException) { parser.parse(%w[vault nope vault://mkit/secret/db#K]) }
      assert_raises(InvalidParametersException) { parser.parse(%w[vault]) }
    end
  end
end
