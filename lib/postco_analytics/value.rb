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
      whole = integer(amount, unit: unit)

      case unit
      when "ratio"
        { value: whole, formatted: format("%.2f%%", whole / 100.0), currency: nil, exponent: RATIO_EXPONENT }
      when "minor_currency_units" then encode_money(whole, currency)
      else { value: whole, formatted: format_count(whole), currency: nil, exponent: nil }
      end
    end

    # The one place a Fraction is divided: a ratio into ten-thousandths rounded half up, an
    # average amount of money into whole minor units rounded half to even.
    def integer(amount, unit:)
      return divide(amount, unit) if amount.is_a?(Fraction)
      raise ArgumentError, "a ratio must be a PostcoAnalytics::Fraction, got #{amount.inspect}" if unit == "ratio"
      return amount if amount.is_a?(Integer)
      return 0 if amount.nil?
      return amount.to_i if amount.is_a?(Numeric) && amount == amount.to_i

      raise ArgumentError, whole_number_message(amount, unit)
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
        formatted: money.format(sign_before_symbol: money.currency.symbol_first?),
        currency: money.currency.iso_code,
        exponent: money.currency.exponent.to_i,
      }
    end

    # A Money object or a fractional amount would otherwise be cut silently: Money#to_i is whole
    # major units, so RM12.34 would read as 12 cents.
    def whole_number_message(amount, unit)
      what = unit == "minor_currency_units" ? "a whole number of minor units (cents)" : "a whole number"
      "a #{unit} figure must be #{what} or a PostcoAnalytics::Fraction, got #{amount.inspect}"
    end

    def divide(fraction, unit)
      unless ["ratio", "minor_currency_units"].include?(unit)
        raise ArgumentError, "only a ratio or money metric can return a Fraction"
      end
      return 0 if fraction.empty?

      if unit == "ratio"
        Rational(fraction.numerator * 10_000, fraction.denominator).round
      else
        Rational(fraction.numerator, fraction.denominator).round(half: :even)
      end
    end
  end
end
