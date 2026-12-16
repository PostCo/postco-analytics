# frozen_string_literal: true

require "test_helper"

class SumTest < Minitest::Test
  Sum = PostcoAnalytics::Sum
  Value = PostcoAnalytics::Value

  def sum(amount, rows) = Sum.new(amount: amount, rows: rows)

  def test_is_empty_only_without_rows
    assert_empty(sum(0, 0))
    refute_empty(sum(0, 2))
    refute_empty(sum(500, 2))
  end

  def test_a_figure_that_is_not_zero_is_never_empty
    refute_empty(sum(500, 0))
  end

  # SQL's SUM over nothing is NULL.
  def test_reads_a_nil_amount_as_zero
    assert_equal(sum(0, 0), sum(nil, 0))
    assert_equal(sum(5, 1), sum(nil, 0) + sum(5, 1))
  end

  def test_adds_amounts_and_rows
    assert_equal(sum(0, 2), [sum(1_000, 1), sum(-1_000, 1)].sum(Sum.zero))
  end

  def test_refuses_to_add_anything_else
    [0, nil, PostcoAnalytics::Fraction.zero].each { |other| assert_raises(TypeError) { sum(1, 1) + other } }
  end

  def test_value_reads_the_amount
    assert_equal(1_234, Value.integer(sum(1_234, 2), unit: "count"))
    assert_equal("$12.34", Value.encode(sum(1_234, 2), unit: "minor_currency_units", currency: "USD")[:formatted])
  end

  def test_value_checks_the_amount_as_it_checks_a_plain_one
    assert_raises(ArgumentError) { Value.integer(sum(12.5, 1), unit: "minor_currency_units") }
    assert_raises(ArgumentError) { Value.integer(sum(Money.new(1_234, "USD"), 1), unit: "minor_currency_units") }
  end

  def test_a_ratio_and_an_average_still_need_a_fraction
    ["ratio", "average"].each { |unit| assert_raises(ArgumentError) { Value.integer(sum(1, 1), unit: unit) } }
  end

  def test_a_reader_merges_two_series_of_sums
    reader = PostcoAnalytics::Reader.new(metric: nil, shop: nil, time_range: nil, grain: nil, filters: {})
    day = Date.new(2026, 6, 1)

    assert_equal({ day => sum(0, 2) }, reader.send(:merge_series, { day => sum(5, 1) }, { day => sum(-5, 1) }))
    assert_equal({ day => 3 }, reader.send(:merge_series, { day => 3 }, { day => nil }))

    rate = PostcoAnalytics::Fraction.new(numerator: 1, denominator: 2)
    assert_equal({ day => rate + rate }, reader.send(:merge_series, { day => rate }, { day => rate }))
  end
end
