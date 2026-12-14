# frozen_string_literal: true

require "test_helper"

class RollupTest < Minitest::Test
  Rollup = PostcoAnalytics::Rollup

  def range(first, last)
    PostcoAnalytics::TimeRange.new(start_date: Date.parse(first), end_date: Date.parse(last), time_zone: "UTC")
  end

  def test_fills_every_day_with_zero
    series = Rollup.series({ Date.new(2026, 6, 2) => 3 }, time_range: range("2026-06-01", "2026-06-03"), grain: "day", week_start: :sunday)

    assert_equal({ Date.new(2026, 6, 1) => 0, Date.new(2026, 6, 2) => 3, Date.new(2026, 6, 3) => 0 }, series)
  end

  # 2026-06-01 is a Monday, so the first Sunday-started week begins on 31 May.
  def test_buckets_weeks_from_the_week_containing_the_first_day
    daily = { Date.new(2026, 6, 1) => 1, Date.new(2026, 6, 6) => 2, Date.new(2026, 6, 7) => 4 }

    series = Rollup.series(daily, time_range: range("2026-06-01", "2026-06-10"), grain: "week", week_start: :sunday)

    assert_equal({ Date.new(2026, 5, 31) => 3, Date.new(2026, 6, 7) => 4 }, series)
  end

  def test_follows_the_week_start_it_is_given
    series = Rollup.series({}, time_range: range("2026-06-01", "2026-06-10"), grain: "week", week_start: :monday)

    assert_equal([Date.new(2026, 6, 1), Date.new(2026, 6, 8)], series.keys)
  end

  def test_buckets_months
    daily = { Date.new(2026, 1, 31) => 1, Date.new(2026, 2, 1) => 2, Date.new(2026, 2, 28) => 3 }

    series = Rollup.series(daily, time_range: range("2026-01-15", "2026-03-01"), grain: "month", week_start: :sunday)

    assert_equal({ Date.new(2026, 1, 1) => 1, Date.new(2026, 2, 1) => 5, Date.new(2026, 3, 1) => 0 }, series)
  end

  def test_ignores_days_outside_the_range
    series = Rollup.series({ Date.new(2026, 5, 31) => 9 }, time_range: range("2026-06-01", "2026-06-01"), grain: "day", week_start: :sunday)

    assert_equal({ Date.new(2026, 6, 1) => 0 }, series)
  end

  def test_adds_the_parts_of_fractions
    fraction = PostcoAnalytics::Fraction
    daily = { Date.new(2026, 6, 1) => fraction.new(numerator: 1, denominator: 4), Date.new(2026, 6, 2) => fraction.new(numerator: 1, denominator: 1) }

    series = Rollup.series(daily, time_range: range("2026-06-01", "2026-06-02"), grain: "month", week_start: :sunday, zero: fraction.zero)

    assert_equal({ Date.new(2026, 6, 1) => fraction.new(numerator: 2, denominator: 5) }, series)
  end

  def test_refuses_a_grain_it_cannot_bucket
    assert_raises(ArgumentError) { Rollup.series({}, time_range: range("2026-06-01", "2026-06-01"), grain: "total", week_start: :sunday) }
  end

  def test_fills_buckets_with_no_days_with_the_zero_given
    fraction = PostcoAnalytics::Fraction
    daily = { Date.new(2026, 6, 1) => fraction.new(numerator: 1, denominator: 4) }

    series = Rollup.series(daily, time_range: range("2026-06-01", "2026-06-02"), grain: "day", week_start: :sunday, zero: fraction.zero)

    assert_equal(fraction.zero, series[Date.new(2026, 6, 2)])
  end

  def test_refuses_a_day_mixing_a_plain_number_into_fractions
    fraction = PostcoAnalytics::Fraction
    daily = { Date.new(2026, 6, 1) => fraction.new(numerator: 1, denominator: 4), Date.new(2026, 6, 2) => 0 }

    assert_raises(TypeError) do
      Rollup.series(daily, time_range: range("2026-06-01", "2026-06-02"), grain: "month", week_start: :sunday)
    end
  end
end
