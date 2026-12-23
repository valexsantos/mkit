# frozen_string_literal: true

require 'yaml'
require 'net/http'
require 'json'
require 'net_http_unix'
require 'securerandom'
require 'erb'
require 'uri'
require 'fileutils'
require 'mkit/client/connection_failed'
require 'mkit/client/request_failed'

module MKIt
  class HttpClient
    def initialize(server_url, my_id)
      @server_url = server_url
      @my_id = my_id
    end

    #
    # http client
    #

    def client(req)
      req['X-API-KEY'] = @my_id
      uri = URI(@server_url)
      case uri.scheme
      when 'https'
        @client = NetX::HTTPUnix.new(uri.host, uri.port)
        @client.use_ssl = true
        @client.verify_mode = OpenSSL::SSL::VERIFY_NONE
      when 'http'
        @client = NetX::HTTPUnix.new(uri.host, uri.port)
      when 'sock'
        @client = NetX::HTTPUnix.new("unix://#{uri.path}")
      else
        raise InvalidParametersException, 'Invalid mkit server uri. Please check configuration'
      end
      ConnectionFailed.wrap(@server_url) { @client.request(req) }
    end

    def request(request, request_data = {})
      req = nil
      uri = request[:uri]
      request[:file] = request_data[:file]
      body = request_data[:body]

      unless request[:params].nil? || request[:params].empty?
        uri = uri + '?' + URI.encode_www_form(request[:params].map { |k| [k, request_data[k].to_s] })
      end
      uri = ERB.new(uri).result_with_hash(request_data)
      # puts "Request URI: #{uri}"

      case request[:verb].to_sym
      when :post
        req = Net::HTTP::Post.new(uri)
        attach_file(req, request[:file])
      when :put
        req = Net::HTTP::Put.new(uri)
        attach_file(req, request[:file])
        attach_text(req, body)
      when :patch
        req = Net::HTTP::Patch.new(uri)
      when :get
        req = Net::HTTP::Get.new(uri)
      when :delete
        req = Net::HTTP::Delete.new(uri)
      when :ws

      end
      response = client(req)
      raise MKIt::RequestFailed.from(response) if response.is_a?(Net::HTTPClientError) || response.is_a?(Net::HTTPServerError)

      response.body
    end

    # a body that is the text itself (the value of `mkit vault set`), not a file of a form
    def attach_text(req, text)
      return if text.nil?

      req.body = text
      req['Content-Type'] = 'text/plain'
    end

    def attach_file(req, file)
      return if file.nil?

      (body, boundary) = attach(file)
      req.body = body
      req['Content-Type'] = "multipart/form-data; boundary=#{boundary}"
    end

    def attach(file)
      boundary = SecureRandom.alphanumeric
      body = []
      body << "--#{boundary}\r\n"
      body << %(Content-Disposition: form-data; name="file"; filename="#{File.basename(file)}"\r\n)
      body << "Content-Type: text/plain\r\n"
      body << "\r\n"
      body << File.read(file)
      body << "\r\n--#{boundary}--\r\n"
      [body.join, boundary]
    end

  end
end
