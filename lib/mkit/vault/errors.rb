# frozen_string_literal: true

module MKIt
  module Vault
    # What went wrong talking to a vault, or reading a reference to one. The message says the vault and where, never a
    # value nor the token. It is not a Container::Error: a vault that fails is not a runtime that is away.
    class Error < StandardError; end
  end
end
