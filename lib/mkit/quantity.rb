# frozen_string_literal: true

module MKIt
  # The amounts of a service definition: `250m` of cpu is a quarter of a core; memory is `256m` (MiB, the way the
  # definitions always said it), `256Mi` or `1Gi`.
  module Quantity
    CPU = /\A(\d+)m\z/.freeze
    MEMORY = /\A(\d+)(m|Mi|Gi)\z/.freeze
    MEBIBYTES = { 'm' => 1, 'Mi' => 1, 'Gi' => 1024 }.freeze

    def self.cpu?(value)
      value.to_s.match?(CPU)
    end

    def self.memory?(value)
      value.to_s.match?(MEMORY)
    end

    # nil for nothing
    def self.millicores(value)
      return nil if value.nil?

      Integer(CPU.match(value.to_s)[1])
    end

    # nil for nothing
    def self.mebibytes(value)
      return nil if value.nil?

      match = MEMORY.match(value.to_s)
      Integer(match[1]) * MEBIBYTES.fetch(match[2])
    end
  end
end
