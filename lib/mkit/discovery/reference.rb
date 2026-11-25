# frozen_string_literal: true

module MKIt
  module Discovery
    class UnknownScheme < StandardError; end

    # A parsed `scheme://name:path` (or a bare absolute path, whose scheme is `local`).
    Reference = Struct.new(:scheme, :name, :path) do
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
        name, path = rest.split(':', 2)
        new(scheme, name, path)
      end
    end
  end
end
