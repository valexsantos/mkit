# frozen_string_literal: true

require 'spec_helper'
require 'yaml'
require 'support/in_memory_db'
require 'support/logger'
require 'mkit/app/model/service'
require 'mkit/app/model/resource'
require 'mkit/quantity'
require 'mkit/tags'

# The services of samples/ are what a person copies: they have to be accepted by the server as they are, say their tags, and
# keep what they use in hand (a memory a pod may not pass, the same as it asks for, and a CPU that is limited).
describe 'the samples' do
  samples = Dir[File.expand_path('../samples/{apps,vault,metrics}/*.yml', __dir__)].sort.filter_map do |file|
    definition = YAML.load_file(file)
    [File.basename(file), definition['service']] if definition.is_a?(Hash) && definition.dig('service', 'image') # otel-collector.yml is a configuration of the collector, not a service
  end

  it 'finds the services' do
    assert_operator samples.size, :>=, 15
  end

  samples.each do |file, service|
    describe file do
      it 'has keys the server knows, and resources and tags it takes' do
        Service.validate_keys(service)
        Resource.validate(service['resources'])

        assert MKIt::Tags.parse(service['tags']).size.between?(1, 2), 'one or two tags'
      end

      it 'asks for as much memory as it may use, and has a CPU limit' do
        resources = service['resources'] || {}
        memory = resources.dig('requests', 'memory')

        refute_nil memory, 'requests.memory'
        assert_equal memory, resources.dig('limits', 'memory')
        refute_nil resources.dig('limits', 'cpu'), 'limits.cpu'
        refute_nil resources.dig('requests', 'cpu'), 'requests.cpu'
      end
    end
  end
end
