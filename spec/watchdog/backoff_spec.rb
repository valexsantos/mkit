# frozen_string_literal: true

require 'spec_helper'
require 'mkit/watchdog/settings'
require 'mkit/watchdog/backoff'

describe MKIt::Watchdog::Backoff do
  let(:backoff) { described_class.new(base: 5, max: 30) }

  it 'does not wait for the first failure, then doubles up to the maximum' do
    assert_equal [0, 5, 10, 20, 30, 30], (0..5).map { |failures| backoff.seconds(failures) }
  end

  it 'takes base and max from the watchdog settings' do
    settings = MKIt::Watchdog.settings({ 'backoff_base' => 2, 'backoff_max' => 3 })
    assert_equal [0, 2, 3], (0..2).map { |n| described_class.from(settings).seconds(n) }
  end
end
