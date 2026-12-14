# frozen_string_literal: true

module PostcoAnalytics
  # Every figure is returned twice: an integer for arithmetic and a string for display.
  # `exponent` lets a caller scale `value` without a currency table: JPY is 0, BHD is 3.
  module Value
    extend self

    UNITS = ["count", "minor_currency_units", "ratio"].freeze
    RATIO_EXPONENT = 4

    # @param amount [Integer, Fraction] a count, an amount in minor currency units, a ratio, or
    #   an average amount of money as its two parts
    def encode(amount, unit:, currency: nil)
      integer = integer(amount, unit: unit)

      case unit
      when "ratio"
        { value: integer, formatted: format("%.2f%%", integer / 100.0), currency: nil, exponent: RATIO_EXPONENT }
      when "minor_currency_units" then encode_money(integer, currency)
      else { value: integer, formatted: format_count(integer), currency: nil, exponent: nil }
      end
    end

    # The one place a Fraction is divided: a ratio into ten-thousandths, an average amount of
    # money into whole minor units, rounded half to even as Money rounds.
    def integer(amount, unit:)
      return divide(amount, unit) if amount.is_a?(Fraction)
      raise ArgumentError, "a ratio must be a PostcoAnalytics::Fraction, got #{amount.inspect}" if unit == "ratio"

      amount.to_i
    end

    # A Fraction is empty when it has nothing to divide by; a zero numerator is a real 0.
    def empty?(amount)
      amount.is_a?(Fraction) ? amount.empty? : amount.to_i.zero?
    end

    def format_count(integer)
      ActiveSupport::NumberHelper.number_to_delimited(integer)
    end

    private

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

    def divide(fraction, unit)
      return 0 if fraction.empty?

      case unit
      when "ratio" then Rational(fraction.numerator * 10_000, fraction.denominator).round
      when "minor_currency_units" then Rational(fraction.numerator, fraction.denominator).round(half: :even)
      else raise ArgumentError, "only a ratio or money metric can return a Fraction"
      end
    end
  end
end
