# frozen_string_literal: true

require 'spec_helper'
require 'yaml'

# The configuration the image starts with when nobody gives it one. The server ignores a client without an id, but the
# image should not start with a placeholder entry: the clients are given by whoever starts the container.
describe 'docker/mkit_config.yml' do
  let(:config) { YAML.load_file(File.expand_path('../docker/mkit_config.yml', __dir__)) }

  it 'has no client at all: the ones that may use it are given by whoever starts the container' do
    assert_equal [], config.dig('mkit', 'clients')
  end

  it 'has no client with an empty id' do
    ids = Array(config.dig('mkit', 'clients')).map { |client| client['id'] }

    assert ids.none? { |id| id.to_s.strip.empty? }, "the image should not have a client without an id: #{ids.inspect}"
  end
end

# mkitd warns about a configuration that other users can read (it may hold the ids of the clients)
describe 'docker/service/mkitd/run' do
  let(:script) { File.read(File.expand_path('../docker/service/mkitd/run', __dir__)) }

  it 'copies the configuration of the image readable only by its owner' do
    assert_match(%r{install -m 600 /opt/mkit/docker/mkit_config.yml /etc/mkit/mkit_config.yml}, script)
  end
end
