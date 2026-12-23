# frozen_string_literal: true

require 'mkit/exceptions'

module MKIt
  # The tags of a service: short labels (`load-test`, `kafka`) to find a group of services. A tag is lower case letters,
  # digits, dot, dash and underscore, up to 16 characters; a service has up to 10. The same tag twice is one.
  module Tags
    PATTERN = /\A[a-z0-9][a-z0-9._-]*\z/.freeze
    MAX_LENGTH = 16
    MAX_PER_SERVICE = 10

    # What a definition or a request says (a list, or a text "a,b"; nil is none) as the list of tags it means: no
    # repeats, in the order given. Raises InvalidConfigurationException for a tag that does not follow the rule, or
    # for too many.
    def self.parse(value)
      list = value.is_a?(String) ? value.split(',') : Array(value)
      tags = list.map { |tag| check(tag) }.uniq
      raise invalid("a service has up to #{MAX_PER_SERVICE} tags, not #{tags.size}") if tags.size > MAX_PER_SERVICE

      tags
    end

    def self.check(tag)
      text = tag.to_s.strip
      return text if text.length <= MAX_LENGTH && PATTERN.match?(text)

      raise invalid("tag #{tag.inspect} must be lower case letters, digits, '.', '-' or '_' " \
                    "(up to #{MAX_LENGTH} characters)")
    end

    def self.invalid(message)
      InvalidConfigurationException.new("MKIt :: Invalid Configuration :: #{message}")
    end
  end
end
