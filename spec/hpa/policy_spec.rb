# frozen_string_literal: true

require 'spec_helper'
require 'mkit/hpa/autoscale'
require 'mkit/hpa/policy'

describe MKIt::HPA::Policy do
  # target 70 (% of the request), up 30 s, down 300 s, tolerance 10 %, bounds 1..10; time in seconds
  def policy(target: 70, up: 30, down: 300, min: 1, max: 10, tolerance: 10)
    described_class.new(autoscale: MKIt::HPA::Autoscale.new(target, up, down), min: min, max: max, tolerance: tolerance)
  end

  # ticks every 15 s from 0 with what is measured each time; returns what each tick decided
  def ticks(subject, current:, uses:, last_scaled_at: nil, from: 0)
    uses.each_with_index.map do |utilization, i|
      subject.decide(current: current, utilization: utilization, now: from + (i * 15), last_scaled_at: last_scaled_at)
    end
  end

  describe 'without a measure' do
    it 'does nothing, and keeps nothing: a missing reading does not count as a recommendation' do
      subject = policy(up: 0)

      assert_nil subject.decide(current: 2, utilization: nil, now: 0, last_scaled_at: nil)
      assert_equal 3, subject.decide(current: 2, utilization: 1.05, now: 15, last_scaled_at: nil)
    end

    it 'does nothing for a service with no pods' do
      assert_nil policy(up: 0).decide(current: 0, utilization: 2.0, now: 0, last_scaled_at: nil)
    end
  end

  describe 'the tolerance' do
    it 'does nothing inside it (a target of 70 and 10% acts above 77, and below 63)' do
      assert_equal [nil], ticks(policy(up: 0, down: 0), current: 4, uses: [0.77])
      assert_equal [nil], ticks(policy(up: 0, down: 0), current: 4, uses: [0.63])
    end

    it 'acts just outside it' do
      assert_equal [5], ticks(policy(up: 0), current: 4, uses: [0.78]) # ceil(4 * 78 / 70) = 5
    end
  end

  describe 'scaling up' do
    it 'recommends ceil(current x use / target)' do
      assert_equal [4], ticks(policy(up: 0), current: 2, uses: [1.4]) # 2 x 140 / 70
      assert_equal [6], ticks(policy(up: 0), current: 4, uses: [1.0]) # ceil(4 x 100 / 70) = 6
    end

    it 'is held to the bounds' do
      assert_equal [10], ticks(policy(up: 0, max: 10), current: 8, uses: [5.0])
    end

    it 'waits one window before it acts, then takes the smallest of what it recommended' do
      # 2 pods; recommendations 4 (140%), 3 (105%), 4 (140%)
      decisions = ticks(policy(up: 30), current: 2, uses: [1.4, 1.05, 1.4])

      assert_equal [nil, nil, 3], decisions
    end

    it 'does not act when one recommendation of the window is not an increase' do
      decisions = ticks(policy(up: 30), current: 2, uses: [1.4, 0.7, 1.4])

      assert_equal [nil, nil, nil], decisions
    end

    it 'acts on the first recommendation with a window of 0' do
      assert_equal [4], ticks(policy(up: 0), current: 2, uses: [1.4])
    end
  end

  describe 'scaling down' do
    it 'waits the whole window after it started, then takes the biggest of what it recommended, one pod only' do
      subject = policy(down: 60)
      # 6 pods, 20% use: recommends 2, then 3 (30%), so the biggest in the window is 3; one pod at a time: 5
      decisions = ticks(subject, current: 6, uses: [0.2, 0.2, 0.3, 0.2, 0.2])

      assert_equal [nil, nil, nil, nil, 5], decisions
    end

    it 'does not leave the bounds' do
      decisions = ticks(policy(down: 0, min: 3), current: 4, uses: [0.1])

      assert_equal [3], decisions
    end

    it 'goes down one pod per window: not before the last change is one window old' do
      subject = policy(down: 60)

      assert_equal [nil, nil, nil, nil, nil], ticks(subject, current: 6, uses: [0.2] * 5, last_scaled_at: 30)
      assert_equal 5, subject.decide(current: 6, utilization: 0.2, now: 90, last_scaled_at: 30)
    end

    it 'does nothing when one recommendation of the window is not a decrease' do
      decisions = ticks(policy(down: 30), current: 4, uses: [0.2, 1.4, 0.2])

      assert_equal [nil, nil, nil], decisions
    end
  end

  describe 'after the daemon started' do
    it 'does not scale down before a whole window of what it saw, even when the use is low from the start' do
      decisions = ticks(policy(down: 300), current: 6, uses: [0.0] * 20)

      assert_equal [nil] * 20, decisions
      assert_equal 5, policy(down: 300).tap { |s| ticks(s, current: 6, uses: [0.0] * 20) }.decide(current: 6, utilization: 0.0, now: 300, last_scaled_at: nil)
    end
  end

  describe '#reset' do
    it 'forgets what it saw: the window starts again' do
      subject = policy(up: 30)
      ticks(subject, current: 2, uses: [1.4, 1.4, 1.4])
      subject.reset

      assert_equal [nil, nil, 4], ticks(subject, current: 2, uses: [1.4, 1.4, 1.4], from: 100)
    end
  end

  # what #last says after each call: the state, the recommendation before it was stabilized, and the time still to wait
  describe 'what it found (#last)' do
    def last(subject)
      [subject.last.state, subject.last.recommended, subject.last.blocked_seconds]
    end

    it 'says there is no reading, and nothing before the first call' do
      subject = policy

      assert_nil subject.last
      subject.decide(current: 2, utilization: nil, now: 0, last_scaled_at: nil)

      assert_equal ['no_reading', nil, nil], last(subject)
    end

    it 'is steady inside the tolerance, with the number it has as the recommendation' do
      subject = policy(up: 0, down: 0)
      subject.decide(current: 4, utilization: 0.7, now: 0, last_scaled_at: nil)

      assert_equal ['steady', 4, nil], last(subject)
    end

    it 'says scaling up with the recommendation, and scaling down' do
      up = policy(up: 0)
      up.decide(current: 2, utilization: 1.4, now: 0, last_scaled_at: nil)
      down = policy(down: 0)
      down.decide(current: 4, utilization: 0.1, now: 0, last_scaled_at: nil)

      assert_equal ['scaling_up', 4, nil], last(up)
      assert_equal ['scaling_down', 1, nil], last(down)
    end

    it 'waits for a window to fill, and says how long is left' do
      subject = policy(up: 30)
      subject.decide(current: 2, utilization: 1.4, now: 0, last_scaled_at: nil)

      assert_equal ['waiting_window', 4, 30], last(subject)

      subject.decide(current: 2, utilization: 1.4, now: 15, last_scaled_at: nil)

      assert_equal ['waiting_window', 4, 15], last(subject)
    end

    it 'waits for the time since the last change to pass before it goes down, and says how long is left' do
      subject = policy(down: 60)
      [0, 15, 30, 45, 60].each { |at| subject.decide(current: 4, utilization: 0.1, now: at, last_scaled_at: 40) }

      assert_equal ['waiting_window', 1, 40], last(subject)
    end

    it 'goes down when that time has passed' do
      subject = policy(down: 60)
      [0, 15, 30, 45, 60].each { |at| subject.decide(current: 4, utilization: 0.1, now: at, last_scaled_at: -100) }

      assert_equal ['scaling_down', 1, nil], last(subject)
    end

    it 'forgets what it found when it starts again' do
      subject = policy
      subject.decide(current: 2, utilization: 1.4, now: 0, last_scaled_at: nil)
      subject.reset

      assert_nil subject.last
    end
  end
end
