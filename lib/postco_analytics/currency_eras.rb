# frozen_string_literal: true

module PostcoAnalytics
  # What a catalog's currency_eras hook returns: the currencies a period's money was recorded in.
  # A product whose shops never change currency can use `CurrencyEras.single`.
  CurrencyEras = Data.define(:currencies) do
    # A catalog hook for a product with one currency per shop for all time.
    # @param currency [#call] shop -> ISO code
    def self.single(currency)
      ->(shop, time_zone:, period:) { new(currencies: [currency.call(shop)].compact) }
    end

    def mixed? = currencies.size > 1
    def single_currency = currencies.one? ? currencies.first : nil
    def summary = currencies.sort.join(" and ").presence
  end
end
