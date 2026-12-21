# frozen_string_literal: true

require 'spec_helper'
require 'mkit/quantity'

describe MKIt::Quantity do
  it 'reads the cpu in millicores' do
    assert_equal 250, described_class.millicores('250m')
    assert_nil described_class.millicores(nil)
  end

  it 'reads the memory in MiB, with Mi or Gi' do
    assert_equal [256, 1024, 2048], %w[256Mi 1Gi 2Gi].map { |text| described_class.mebibytes(text) }
    assert_nil described_class.mebibytes(nil)
  end

  it 'says what is an amount' do
    assert described_class.cpu?('250m')
    refute described_class.cpu?('250Mi')
    refute described_class.cpu?('500')
    assert described_class.memory?('1Gi')
    refute described_class.memory?('1G')
    refute described_class.memory?('256m') # m is a milli, as it is for the cpu: write 256Mi
    refute described_class.memory?('1Gi ')
  end
end
