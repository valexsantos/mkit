# frozen_string_literal: true

module MKIt
  module Discovery
    class UnknownScheme < StandardError; end

    # A parsed `scheme://name:path[:mode]` (or a bare absolute path, whose scheme is `local`); the mode is `ro` or nothing.
    Reference = Struct.new(:scheme, :name, :path, :mode) do
      LOCAL = 'local'

      def self.parse(uri)
        text = uri.to_s
        if (match = %r{\A([a-z][a-z0-9+.-]*)://(.*)\z}.match(text))
          scheme = match[1]
          rest = match[2]
        elsif text.start_with?('/')
          scheme = LOCAL
          rest = text
        else
          raise UnknownScheme, "no scheme in #{text.inspect}"
        end
        name, path, mode = rest.split(':', 3)
        new(scheme, name, path, mode)
      end

      # `:ro` or nothing: what the public format adds after the path
      def mode_suffix = mode ? ":#{mode}" : ''
    end
  end
end
