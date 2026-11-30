# frozen_string_literal: true

require 'spec_helper'
require 'rack/test'
require 'tmpdir'
require 'fileutils'
require 'mkit/ui_middleware'

describe MKIt::UiMiddleware do
  include Rack::Test::Methods

  def app
    root = @root
    Rack::Builder.new do
      use MKIt::UiMiddleware, root: root
      run ->(env) { [200, { 'content-type' => 'text/plain' }, ["downstream #{env['PATH_INFO']}"]] }
    end
  end

  before do
    @tmp = Dir.mktmpdir
    @root = File.join(@tmp, 'ui')
    FileUtils.mkdir_p(File.join(@root, 'js'))
    File.write(File.join(@root, 'index.html'), '<html>dashboard</html>')
    File.write(File.join(@root, 'app.css'), 'body{}')
    File.write(File.join(@root, 'js', 'app.js'), 'export {}')
    File.write(File.join(@tmp, 'secret.txt'), 'the configuration')
  end

  after { FileUtils.remove_entry(@tmp) }

  it 'serves the page at /ui/ without any key' do
    get '/ui/'

    assert_equal 200, last_response.status
    assert_equal '<html>dashboard</html>', last_response.body
    assert_match(%r{text/html}, last_response.content_type)
  end

  it 'redirects /ui to /ui/, so that the relative links of the page work' do
    get '/ui'

    assert_equal 301, last_response.status
    assert_equal '/ui/', last_response.headers['location']
  end

  it 'serves its files with their type' do
    get '/ui/app.css'
    assert_equal 200, last_response.status
    assert_match(%r{text/css}, last_response.content_type)

    get '/ui/js/app.js'
    assert_equal 200, last_response.status
    assert_match(%r{javascript}, last_response.content_type)
  end

  it 'only lets the page load what comes from itself, and nothing be sniffed or cached' do
    get '/ui/'

    assert_equal "default-src 'self'", last_response.headers['content-security-policy']
    assert_equal 'no-cache', last_response.headers['cache-control']
    assert_equal 'nosniff', last_response.headers['x-content-type-options']
  end

  it 'answers 404 for a file that is not there' do
    get '/ui/nope.js'

    assert_equal 404, last_response.status
  end

  ['/ui/../secret.txt', '/ui/%2e%2e/secret.txt', '/ui/..%2fsecret.txt', '/ui//../secret.txt'].each do |path|
    it "never serves a file outside the page (#{path})" do
      get path

      refute_equal 200, last_response.status
      refute_match(/the configuration/, last_response.body)
    end
  end

  it 'leaves every other path to the application, the api included' do
    get '/api/v1/overview'

    assert_equal 'downstream /api/v1/overview', last_response.body
  end

  it 'does not take /uifoo for a path of the page' do
    get '/uifoo'

    assert_equal 'downstream /uifoo', last_response.body
  end

  it 'serves nothing but a read: a PUT is not allowed' do
    put '/ui/app.css'

    assert_includes [404, 405], last_response.status
  end
end
