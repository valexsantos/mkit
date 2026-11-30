# frozen_string_literal: true

module MKIt
  # Keeps what is expensive to work out for a while. A value is computed once per ttl seconds and shared by every
  # caller; a computation that raises is not kept, the next call tries again.
  class TtlCache
    def initialize(ttl:, clock: -> { Time.now })
      @ttl = ttl
      @clock = clock
      @entries = {}
      @mutex = Mutex.new
    end

    def fetch(key)
      @mutex.synchronize do
        value, expires_at = @entries[key]
        return value if expires_at && @clock.call < expires_at

        value = yield
        @entries[key] = [value, @clock.call + @ttl]
        value
      end
    end
  end
end
