# frozen_string_literal: true

module PostcoAnalytics
  # A ratio, an average, or an average amount of money, as its two parts. Value divides it once, at the end,
  # so sums of Fractions stay exact across days and groups.
  Fraction = Data.define(:numerator, :denominator) do
    def self.zero = new(numerator: 0, denominator: 0)

    # Only another Fraction: an Integer has a numerator and a denominator of 1, so it would
    # silently count as one more.
    def +(other)
      raise TypeError, "cannot add #{other.inspect} to a PostcoAnalytics::Fraction" unless other.is_a?(Fraction)

      Fraction.new(numerator: numerator + other.numerator, denominator: denominator + other.denominator)
    end

    def empty? = denominator.zero?
  end
end
