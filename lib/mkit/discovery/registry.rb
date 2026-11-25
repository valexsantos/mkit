# frozen_string_literal: true

require 'mkit/discovery/reference'

module MKIt
  module Discovery
    # Resolvers by scheme. A resolver answers `scheme`, `ctype` and whatever its kind of reference needs
    # (volumes: deploy(ref), remove(ref), uri(ref)).
    class Registry
      def initialize
        @resolvers = {}
      end

      def register(resolver)
        @resolvers[resolver.scheme] = resolver
        self
      end

      def for_scheme(scheme)
        @resolvers.fetch(scheme) { raise UnknownScheme, "no resolver for scheme #{scheme.inspect}" }
      end

      def for_ctype(ctype)
        @resolvers.values.find { |r| r.ctype.to_s == ctype.to_s } ||
          raise(UnknownScheme, "no resolver for #{ctype.inspect}")
      end

      def parse(uri)
        Reference.parse(uri)
      end

      def resolver_for(uri)
        for_scheme(parse(uri).scheme)
      end
    end
  end
end
