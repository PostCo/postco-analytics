# frozen_string_literal: true

module PostcoAnalytics
  class FilterSet
    def initialize(shop:, metric:)
      @shop = shop
      @metric = metric
    end

    # @return [Hash<String, Array<String>>] the filters to query with
    def validate!(filters)
      filters.to_h do |key, values|
        unless @metric.filters.include?(key.to_s)
          raise FilterNotAllowedError, "Metric '#{@metric.key}' does not accept the filter '#{key}'. " \
            "Accepted filters are #{@metric.filters.presence&.join(", ") || "none"}."
        end

        list = Array.wrap(values)
        raise InvalidArgumentError, "Filter '#{key}' was given no values." if list.empty?

        if list.size > Limits::MAX_FILTER_VALUES_PER_KEY
          raise InvalidArgumentError,
            "Filter '#{key}' has #{list.size} values. Maximum is " \
              "#{Limits::MAX_FILTER_VALUES_PER_KEY} per key."
        end

        filter = @metric.reader.filter(key.to_s)
        vocabulary = @metric.catalog.filter_vocabulary
        accepted = filter.validate!(key, list, shop: @shop, vocabulary: vocabulary)
        [key.to_s, accepted_values!(accepted, vocabulary, key)]
      end
    end

    private

    # The vocabulary's answer becomes the values the reader filters by, so returning nothing
    # would silently filter everything out.
    def accepted_values!(accepted, vocabulary, key)
      return accepted if accepted.is_a?(Array) && accepted.any?

      raise ArgumentError,
        "#{vocabulary}#validate! must return the accepted values of filter '#{key}' as a non-empty " \
          "Array; it returned #{accepted.inspect}"
    end
  end
end
