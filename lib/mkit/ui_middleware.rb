# frozen_string_literal: true

require 'rack'
require 'rack/files'

module MKIt
  # Serves the dashboard (lib/mkit/app/public/ui) under /ui/. It sits in front of the controllers, so the page loads
  # without the X-API-KEY the controllers ask for (the key is for the data: every call of the page to /api/v1 sends
  # it). The files are the code of the page, not a secret.
  class UiMiddleware
    PREFIX = '/ui'
    DEFAULT_ROOT = File.expand_path('app/public/ui', __dir__)
    # the page may only load what comes from itself: no script of another origin can read the key it keeps
    HEADERS = {
      'content-security-policy' => "default-src 'self'",
      'cache-control' => 'no-cache',
      'x-content-type-options' => 'nosniff',
      'referrer-policy' => 'no-referrer'
    }.freeze

    def initialize(app, root: DEFAULT_ROOT)
      @app = app
      @files = Rack::Files.new(root)
    end

    def call(env)
      path = env['PATH_INFO'].to_s
      return @app.call(env) unless path == PREFIX || path.start_with?("#{PREFIX}/")
      return [301, { 'location' => "#{PREFIX}/", 'content-length' => '0' }, []] if path == PREFIX

      serve(env, path.delete_prefix(PREFIX))
    end

    private

    def serve(env, path)
      path = '/index.html' if path == '/'
      status, headers, body = @files.call(env.merge('PATH_INFO' => path))
      [status, headers.merge(HEADERS), body]
    end
  end
end
