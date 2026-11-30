# frozen_string_literal: true

require 'json'
require 'base64'

# Payloads recorded from a real Docker daemon (make capture-fixtures), see spec/fixtures/docker/api-*/VERSION.json.
module DockerFixtures
  DIR = File.expand_path('../fixtures/docker', __dir__)

  module_function

  # newest recorded API version
  def api_dir
    Dir[File.join(DIR, 'api-*')].max_by { |d| Gem::Version.new(File.basename(d).delete_prefix('api-')) }
  end

  def inspect_of(name)
    load("inspect_#{name}.json")
  end

  def events_of(name)
    load("events_#{name}.json")
  end

  # what a list endpoint answered (containers, images, volumes, volumes_usage, system_info, system_df, version)
  def listing(name)
    load("list_#{name}.json")
  end

  # raw bytes of the log stream
  def logs(name)
    Base64.strict_decode64(load("logs_#{name}.json").fetch('base64'))
  end

  def load(file)
    JSON.parse(File.read(File.join(api_dir, file)))
  end
end
