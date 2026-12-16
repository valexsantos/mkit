# frozen_string_literal: true

require 'spec_helper'
require 'mkit/client/command_parser'

describe CommandParser do
  let(:parser) { described_class.new }

  describe 'rm-pod' do
    it 'deletes the pod of the service' do
      parsed = parser.parse(%w[rm-pod web 42f0ab12cd34])
      assert_equal :delete, parsed[:request][:verb].to_sym
      assert_equal '/api/v1/services/<%=id%>/pods/<%=pod_id%>', parsed[:request][:uri]
      assert_equal({ id: 'web', pod_id: '42f0ab12cd34' }, parsed[:data])
    end

    it 'needs the pod: it never falls back to removing the service' do
      assert_raises(InvalidParametersException) { parser.parse(%w[rm-pod web]) }
    end
  end
end
