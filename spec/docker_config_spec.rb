# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

# The configuration the image starts with when nobody gives it one. A client with an empty id lets in a request that has
# no X-API-Key (the server compares the key it got, nil, with the ids it has).
describe 'docker/mkit_config.yml' do
  let(:config) { YAML.load_file(File.expand_path('../docker/mkit_config.yml', __dir__)) }

  it 'has no client at all: the ones that may use it are given by whoever starts the container' do
    assert_equal [], config.dig('mkit', 'clients')
  end

  it 'has no client with an empty id' do
    ids = Array(config.dig('mkit', 'clients')).map { |client| client['id'] }

    assert ids.none? { |id| id.to_s.strip.empty? }, "an empty client id lets a request without a key in: #{ids.inspect}"
  end
end
