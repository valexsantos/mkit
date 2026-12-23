# frozen_string_literal: true

require 'spec_helper'
require 'mkit/client/http_client'

describe MKIt::HttpClient do
  it 'sends the body of a put as the text it is, with the key of the client' do
    with_fake_vault({ ['PUT', '/mkit/vault/secret'] => [200, "ok\n"] }) do |address, requests|
      answer = described_class.new(address, 'my-id').request({ verb: 'put', uri: '/mkit/vault/secret?ref=x' }, { body: 'p4ss word' })

      assert_equal "ok\n", answer
      assert_equal 'p4ss word', requests.last[:body]
      assert_equal 'text/plain', requests.last[:headers]['content-type']
      assert_equal 'my-id', requests.last[:headers]['x-api-key']
      refute_includes requests.last[:target], 'p4ss'
    end
  end

  it 'sends no body when there is none' do
    with_fake_vault({ ['PUT', '/services/1/stop'] => [200, 'ok'] }) do |address, requests|
      described_class.new(address, 'id').request({ verb: 'put', uri: '/services/1/stop' }, {})

      assert_nil requests.last[:body]
    end
  end

  it 'encodes the values of the query: a space or an & is part of the value' do
    with_fake_vault({ ['PUT', '/services/1/tags'] => [200, 'ok'] }) do |address, requests|
      described_class.new(address, 'id').request({ verb: 'put', uri: '/services/1/tags', params: %i[add] },
                                                 { add: 'Bad Tag&x=1' })

      assert_equal '/services/1/tags?add=Bad+Tag%26x%3D1', requests.last[:target]
    end
  end
end
