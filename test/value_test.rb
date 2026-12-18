# frozen_string_literal: true

require "test_helper"

class ValueTest < Minitest::Test
  Value = PostcoAnalytics::Value
  Fraction = PostcoAnalytics::Fraction

  def test_a_count_is_an_integer_and_a_delimited_string
    assert_equal(
      { value: 12_345, formatted: "12,345", currency: nil, exponent: nil },
      Value.encode(12_345, unit: "count"),
    )
  end

  def test_money_carries_its_currency_and_exponent
    assert_equal(
      { value: 10_000, formatted: Money.new(10_000, "MYR").format, currency: "MYR", exponent: 2 },
      Value.encode(10_000, unit: "minor_currency_units", currency: "myr"),
    )
  end

  def test_a_zero_decimal_currency_reports_exponent_zero
    assert_equal(0, Value.encode(500, unit: "minor_currency_units", currency: "JPY")[:exponent])
  end

  # Whatever the app sets for its own pages.
  def test_the_minus_sign_comes_first_in_every_currency
    rules = Money.default_formatting_rules

    [{ sign_before_symbol: true }, { sign_before_symbol: false }, {}].each do |setting|
      Money.default_formatting_rules = setting
      formatted = ["USD", "MYR", "SEK"].to_h do |currency|
        [currency, [-123_456, 123_456].map { Value.encode(_1, unit: "minor_currency_units", currency: currency)[:formatted] }]
      end

      assert_equal(
        { "USD" => ["-$1,234.56", "$1,234.56"], "MYR" => ["-RM1,234.56", "RM1,234.56"], "SEK" => ["-1 234,56 kr", "1 234,56 kr"] },
        formatted, "with #{setting.inspect}",
      )
    end
  ensure
    Money.default_formatting_rules = rules
  end

  def test_a_ratio_is_divided_once_into_ten_thousandths
    assert_equal(
      { value: 1234, formatted: "12.34%", currency: nil, exponent: 4 },
      Value.encode(Fraction.new(numerator: 1234, denominator: 10_000), unit: "ratio"),
    )
  end

  def test_a_ratio_rounds_to_the_nearest_ten_thousandth
    assert_equal(3333, Value.encode(Fraction.new(numerator: 1, denominator: 3), unit: "ratio")[:value])
    assert_equal(6667, Value.encode(Fraction.new(numerator: 2, denominator: 3), unit: "ratio")[:value])
  end

  def test_a_ratio_over_nothing_is_zero_and_empty
    fraction = Fraction.new(numerator: 0, denominator: 0)

    assert_equal(0, Value.encode(fraction, unit: "ratio")[:value])
    assert(Value.empty?(fraction))
  end

  def test_a_zero_ratio_over_something_is_not_empty
    refute(Value.empty?(Fraction.new(numerator: 0, denominator: 40)))
  end

  def test_a_ratio_metric_must_return_a_fraction
    assert_raises(ArgumentError) { Value.encode(12, unit: "ratio") }
  end

  def test_a_count_metric_must_not_return_a_fraction
    assert_raises(ArgumentError) { Value.encode(Fraction.new(numerator: 1, denominator: 2), unit: "count") }
  end

  def test_fractions_add_their_parts
    sum = Fraction.new(numerator: 1, denominator: 4) + Fraction.new(numerator: 3, denominator: 4)

    assert_equal(Fraction.new(numerator: 4, denominator: 8), sum)
  end

  def test_an_average_amount_of_money_is_divided_once_into_whole_minor_units
    assert_equal(
      { value: 333, formatted: Money.new(333, "MYR").format, currency: "MYR", exponent: 2 },
      Value.encode(Fraction.new(numerator: 1_000, denominator: 3), unit: "minor_currency_units", currency: "MYR"),
    )
  end

  def test_an_average_amount_of_money_rounds_half_to_even
    assert_equal(2, Value.integer(Fraction.new(numerator: 5, denominator: 2), unit: "minor_currency_units"))
    assert_equal(4, Value.integer(Fraction.new(numerator: 7, denominator: 2), unit: "minor_currency_units"))
  end

  def test_an_average_over_nothing_is_zero_and_empty
    fraction = Fraction.new(numerator: 0, denominator: 0)

    assert_equal(0, Value.encode(fraction, unit: "minor_currency_units", currency: "MYR")[:value])
    assert(Value.empty?(fraction))
  end

  def test_a_count_metric_must_not_return_even_an_empty_fraction
    assert_raises(ArgumentError) { Value.encode(Fraction.zero, unit: "count") }
  end

  def test_a_ratio_rounds_a_half_up
    assert_equal(1, Value.integer(Fraction.new(numerator: 1, denominator: 20_000), unit: "ratio"))
  end

  def test_a_fraction_refuses_to_add_an_integer
    assert_raises(TypeError) { Fraction.new(numerator: 900, denominator: 3) + 100 }
  end

  def test_money_refuses_a_money_object
    error = assert_raises(ArgumentError) { Value.encode(Money.new(1234, "MYR"), unit: "minor_currency_units", currency: "MYR") }

    assert_match(/whole number of minor units/, error.message)
  end

  def test_money_refuses_a_fractional_amount
    assert_raises(ArgumentError) { Value.integer(1666.67, unit: "minor_currency_units") }
  end

  def test_money_takes_a_whole_decimal_from_a_numeric_sum
    assert_equal(1_200, Value.integer(BigDecimal("1200.0"), unit: "minor_currency_units"))
  end

  def test_an_average_is_divided_once_into_tenths_rounded_half_up
    { [87, 20] => [44, "4.4"], [5, 1] => [50, "5.0"], [1, 3] => [3, "0.3"], [98_765, 10] => [98_765, "9,876.5"] }
      .each do |(numerator, denominator), (value, formatted)|
        assert_equal(
          { value: value, formatted: formatted, currency: nil, exponent: 1 },
          Value.encode(Fraction.new(numerator: numerator, denominator: denominator), unit: "average"),
        )
      end
  end

  def test_an_average_over_no_rows_has_no_figure
    assert_equal({ value: nil, formatted: nil, currency: nil, exponent: 1 }, Value.encode(Fraction.zero, unit: "average"))
  end

  def test_an_average_of_zeros_is_a_real_zero
    assert_equal("0.0", Value.encode(Fraction.new(numerator: 0, denominator: 3), unit: "average")[:formatted])
  end

  # An Integer 4 would otherwise read as 0.4.
  def test_an_average_metric_must_return_a_fraction
    error = assert_raises(ArgumentError) { Value.encode(4, unit: "average") }

    assert_equal("an average must be a PostcoAnalytics::Fraction, got 4", error.message)
  end

  def test_the_minus_sign_comes_first_under_an_app_wide_format
    rules = Money.default_formatting_rules
    Money.default_formatting_rules = { format: "%n %u" }

    assert_equal("-1,234.56 $", Value.encode(-123_456, unit: "minor_currency_units", currency: "USD")[:formatted])
  ensure
    Money.default_formatting_rules = rules
  end

  # A minus sign belongs to the figure, never to the digits that get grouped.
  def test_a_negative_count_keeps_its_minus_sign_ahead_of_the_digits
    { 0 => "0", 100 => "100", 1_234_567 => "1,234,567", -1 => "-1", -99 => "-99", -100 => "-100", -240 => "-240", -999 => "-999", -1000 => "-1,000", -123_456 => "-123,456" }
      .each do |number, formatted|
        assert_equal(
          { value: number, formatted: formatted, currency: nil, exponent: nil },
          Value.encode_whole(number, unit: "count"),
          "count #{number}",
        )
      end
  end

  def test_a_negative_average_keeps_its_minus_sign_and_its_tenth
    { -990 => "-99.0", -1000 => "-100.0", -2400 => "-240.0", -10_005 => "-1,000.5", -1_234_560 => "-123,456.0", 1_000 => "100.0", 12_340_005 => "1,234,000.5" }
      .each do |whole, formatted|
        assert_equal(
          { value: whole, formatted: formatted, currency: nil, exponent: 1 },
          Value.encode_whole(whole, unit: "average"),
          "average #{whole}",
        )
      end
  end

  def test_a_negative_ratio_and_amount_of_money_are_unchanged
    assert_equal("-12.34%", Value.encode_whole(-1234, unit: "ratio")[:formatted])
    assert_equal("-$1,234.56", Value.encode_whole(-123_456, unit: "minor_currency_units", currency: "USD")[:formatted])
  end
end
