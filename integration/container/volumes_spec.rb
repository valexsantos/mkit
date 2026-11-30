# frozen_string_literal: true

require 'support'

describe 'Container::Docker::Volumes (real daemon)' do
  it 'creates, finds and removes a volume' do
    name = unique(:volumes)
    volumes.create(name)

    assert_equal name, volumes.find(name)['Name']
    volumes.remove(name)
    assert_nil volumes.find(name)
  end

  it 'returns nil for a volume that does not exist' do
    assert_nil volumes.find('mkit-it-nope')
  end
end
