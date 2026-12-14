# frozen_string_literal: true

module PostcoAnalytics
  # A ratio as its two counts. The gem divides once, in #to_i, into ten-thousandths.
  Fraction = Data.define(:numerator, :denominator) do
    def self.zero = new(numerator: 0, denominator: 0)

    def +(other)
      Fraction.new(numerator: numerator + other.numerator, denominator: denominator + other.denominator)
    end

    # Zero when there is nothing to divide by; Value reports that case as empty.
    def to_i
      return 0 if denominator.zero?

      Rational(numerator * 10_000, denominator).round
    end

    def empty? = denominator.zero?
  end
end
