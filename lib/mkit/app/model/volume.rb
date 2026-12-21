require 'mkit/ctypes'
require 'mkit/container/registry'
require 'mkit/discovery/volume_resolvers'
require 'fileutils'

class Volume < ActiveRecord::Base
  MODES = %w[ro].freeze

  belongs_to :service
  before_destroy :clean_up

  def self.create(service, volume)
    ref = MKIt::Discovery.registry.parse(volume)
    raise_bad_configuration "volume #{volume} mode '#{ref.mode}' is not known (#{MODES.join(', ')})" if ref.mode && !MODES.include?(ref.mode)

    Volume.new(
      service: service,
      name: ref.name,
      path: ref.path,
      read_only: ref.mode == 'ro',
      ctype: MKIt::Discovery.registry.for_scheme(ref.scheme).ctype
    )
  end

  # the public `scheme://name:path` form
  def uri
    resolver.uri(reference)
  end

  def deploy
    resolver.deploy(reference)
  end

  def delete_volume
    resolver.remove(reference)
  end

  def clean_up
    # nop
  end

  private

  def resolver
    MKIt::Discovery.registry.for_ctype(self.ctype)
  end

  def reference
    MKIt::Discovery::Reference.new(resolver.scheme, self.name, self.path, (Volume::MODES.first if self.read_only))
  end
end
