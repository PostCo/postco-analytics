# frozen_string_literal: true

module PostcoAnalytics
  # Every figure is returned twice: an integer for arithmetic and a string for display. Both are
  # null for an `average` over no rows.
  # `exponent` lets a caller scale `value` without a currency table: JPY is 0, BHD is 3.
  module Value
    extend self

    UNITS = ["count", "minor_currency_units", "ratio", "average"].freeze
    RATIO_EXPONENT = 4
    AVERAGE_EXPONENT = 1

    # @param amount [Integer, Sum, Fraction] a count, an amount in minor currency units, or the two
    #   parts of a ratio, an average or an average amount of money
    def encode(amount, unit:, currency: nil)
      # No rows have no average: 0.0 would read as a real score. A ratio and an average amount of money show 0.
      if unit == "average" && amount.is_a?(Fraction) && amount.empty?
        return { value: nil, formatted: nil, currency: nil, exponent: AVERAGE_EXPONENT }
      end

      encode_whole(integer(amount, unit: unit), unit: unit, currency: currency)
    end

    # @param whole [Integer] what `integer` gives, or the difference between two of them
    def encode_whole(whole, unit:, currency: nil)
      case unit
      when "ratio"
        { value: whole, formatted: format("%.2f%%", whole / 100.0), currency: nil, exponent: RATIO_EXPONENT }
      when "average"
        { value: whole, formatted: format_count(format("%.1f", whole / 10.0)), currency: nil, exponent: AVERAGE_EXPONENT }
      when "minor_currency_units" then encode_money(whole, currency)
      else { value: whole, formatted: format_count(whole), currency: nil, exponent: nil }
      end
    end

    # The one place a Fraction is divided: a ratio into ten-thousandths and an average into
    # tenths, both rounded half up; an average amount of money into whole minor units, half to even.
    def integer(amount, unit:)
      return divide(amount, unit) if amount.is_a?(Fraction)
      if ["ratio", "average"].include?(unit)
        raise ArgumentError, "#{unit == "average" ? "an" : "a"} #{unit} must be a PostcoAnalytics::Fraction, got #{amount.inspect}"
      end

      amount = amount.amount if amount.is_a?(Sum)
      return amount if amount.is_a?(Integer)
      return 0 if amount.nil?
      return amount.to_i if amount.is_a?(Numeric) && amount == amount.to_i

      raise ArgumentError, whole_number_message(amount, unit)
    end

    # A Fraction is empty when it has nothing to divide by; a zero numerator is a real 0. A Sum knows
    # its rows. A plain 0 can't say, so it counts as empty.
    def empty?(amount)
      case amount
      when Fraction, Sum then amount.empty?
      else amount.to_i.zero?
      end
    end

    # @param number [Integer, String] a count, or an average already rounded to its tenth such as "-100.0"
    # The sign comes off before the digits are grouped: grouped together, "-100" reads "-,100".
    def format_count(number)
      digits = number.to_s
      return ActiveSupport::NumberHelper.number_to_delimited(number) unless digits.start_with?("-")

      "-#{ActiveSupport::NumberHelper.number_to_delimited(digits.delete_prefix("-"))}"
    end

    private

    # Read back off the Money, so `currency` can never name something other than what `formatted` rendered.
    def encode_money(integer, currency)
      money = Money.new(integer, currency.to_s.upcase.presence)
      {
        value: integer,
        # Not Money's own sign, which lands by the symbol in currencies that put it last.
        formatted: money.negative? ? "-#{money.abs.format}" : money.format,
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
      raise ArgumentError, "only a ratio, average or money metric can return a Fraction" if unit == "count"
      return 0 if fraction.empty?

      case unit
      when "ratio" then Rational(fraction.numerator * (10**RATIO_EXPONENT), fraction.denominator).round
      when "average" then Rational(fraction.numerator * (10**AVERAGE_EXPONENT), fraction.denominator).round
      else Rational(fraction.numerator, fraction.denominator).round(half: :even)
      end
    end
  end
end
