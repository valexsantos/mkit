class Hash
  def remove_symbols_from_keys
    self.each_with_object({}) do |(k, v), new_hash|
      new_key = k.to_s
      new_value = if v.is_a?(Hash)
                    v.remove_symbols_from_keys
                  elsif v.is_a?(Array)
                    v.map { |item| item.is_a?(Hash) ? item.remove_symbols_from_keys : item }
                  else
                    v
                  end
      new_hash[new_key] = new_value
    end
  end
end
