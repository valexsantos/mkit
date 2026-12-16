# frozen_string_literal: true

module MKIt
  # The server answered, and said no (a 4xx or a 5xx). The message is what the server said, to be printed as it is,
  # without a trace; when it said nothing readable (empty, or a page), it is the status.
  class RequestFailed < StandardError
    def self.from(response)
      text = response.body.to_s.strip
      text = "#{response.code} #{response.message}" if text.empty? || text.start_with?('<')
      new(text)
    end
  end
end
