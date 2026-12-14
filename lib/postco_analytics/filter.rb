# frozen_string_literal: true

module PostcoAnalytics
  # One filter a reader family can apply: the kind of value it accepts, and how that value
  # narrows the rows. `kind` names a kind of value, not a filter; the catalog's vocabulary knows kinds.
  Filter = Struct.new(:kind, :apply, keyword_init: true) do
    def validate!(key, list, shop:, vocabulary:)
      vocabulary.new(shop: shop).validate!(kind, key, list)
    end
  end
end
