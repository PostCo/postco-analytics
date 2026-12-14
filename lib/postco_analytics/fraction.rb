# frozen_string_literal: true

module PostcoAnalytics
  # A ratio, or an average amount of money, as its two parts. Value divides it once, at the end,
  # so sums of Fractions stay exact across days and groups.
  Fraction = Data.define(:numerator, :denominator) do
    def self.zero = new(numerator: 0, denominator: 0)

    def +(other)
      Fraction.new(numerator: numerator + other.numerator, denominator: denominator + other.denominator)
    end

    def empty? = denominator.zero?
  end
end
