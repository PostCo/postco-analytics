# frozen_string_literal: true

module PostcoAnalytics
  # Every figure is returned twice: an integer for arithmetic and a string for display.
  # `exponent` lets a caller scale `value` without a currency table: JPY is 0, BHD is 3.
  module Value
    extend self

    UNITS = ["count", "minor_currency_units", "ratio"].freeze
    RATIO_EXPONENT = 4

    # @param amount [Integer, Fraction] a count, an amount in minor currency units, or a ratio
    def encode(amount, unit:, currency: nil)
      case unit
      when "ratio" then encode_ratio(amount)
      when "minor_currency_units" then encode_money(integer(amount), currency)
      else
        integer = integer(amount)
        { value: integer, formatted: format_count(integer), currency: nil, exponent: nil }
      end
    end

    # A ratio is empty when it has nothing to divide by; a zero numerator is a real 0%.
    def empty?(amount)
      amount.is_a?(Fraction) ? amount.empty? : amount.to_i.zero?
    end

    def format_count(integer)
      ActiveSupport::NumberHelper.number_to_delimited(integer)
    end

    private

    def encode_ratio(amount)
      raise ArgumentError, "a ratio must be a PostcoAnalytics::Fraction, got #{amount.inspect}" unless amount.is_a?(Fraction)

      integer = amount.to_i
      { value: integer, formatted: format("%.2f%%", integer / 100.0), currency: nil, exponent: RATIO_EXPONENT }
    end

    # Read back off the Money, so `currency` can never name something other than what `formatted` rendered.
    def encode_money(integer, currency)
      money = Money.new(integer, currency.to_s.upcase.presence)
      {
        value: integer,
        formatted: money.format,
        currency: money.currency.iso_code,
        exponent: money.currency.exponent.to_i,
      }
    end

    def integer(amount)
      raise ArgumentError, "only a ratio metric can return a Fraction" if amount.is_a?(Fraction)

      amount.to_i
    end
  end
end
