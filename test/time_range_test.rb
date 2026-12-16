# frozen_string_literal: true

require "test_helper"

class TimeRangeTest < Minitest::Test
  include ActiveSupport::Testing::TimeHelpers

  TimeRange = PostcoAnalytics::TimeRange
  ZONE = "Asia/Kuala_Lumpur"

  def resolve(**arguments) = TimeRange.resolve(time_zone: ZONE, **arguments)

  def at_local(time, &block)
    travel_to(ActiveSupport::TimeZone[ZONE].parse(time), &block)
  end

  def test_resolves_explicit_dates_in_the_shops_zone
    range = resolve(start_date: "2026-06-01", end_date: "2026-06-30")

    assert_equal({ start: "2026-06-01", end: "2026-06-30" }, range.to_h)
    assert_equal(ZONE, range.time_zone)
    assert_equal(30, range.days)
  end

  def test_runs_queries_from_local_midnight_to_local_end_of_day
    bounds = resolve(start_date: "2026-06-01", end_date: "2026-06-01").to_time_range

    assert_equal(Time.utc(2026, 5, 31, 16), bounds.first.utc)
    assert_equal(Time.utc(2026, 6, 1, 15, 59, 59), bounds.last.utc.change(usec: 0))
  end

  def test_resolves_a_relative_range_against_the_shops_today
    # 01:00 on 1 July in Kuala Lumpur is still 30 June in UTC.
    at_local("2026-07-01 01:00") do
      assert_equal({ start: "2026-07-01", end: "2026-07-01" }, resolve(relative_range: "this_month").to_h)
      assert_equal({ start: "2026-06-01", end: "2026-06-30" }, resolve(relative_range: "previous_month").to_h)
      assert_equal({ start: "2026-06-25", end: "2026-07-01" }, resolve(relative_range: "last_7_days").to_h)
      assert_equal({ start: "2026-06-18", end: "2026-06-24" }, resolve(relative_range: "previous_7_days").to_h)
    end
  end

  def test_remembers_which_relative_range_it_came_from
    at_local("2026-07-15 12:00") { assert_equal("this_month", resolve(relative_range: "this_month").relative_range) }
  end

  def test_refuses_both_forms_at_once
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) do
      resolve(relative_range: "last_7_days", start_date: "2026-06-01")
    end

    assert_equal("Provide either relative_range or start_date and end_date, not both.", error.message)
  end

  def test_refuses_no_range
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve }

    assert_match(/A time range is required/, error.message)
  end

  def test_refuses_an_unknown_relative_range
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve(relative_range: "last_week") }

    assert_match(/Unknown relative_range 'last_week'. Valid values are last_7_days/, error.message)
  end

  def test_refuses_a_malformed_date
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve(start_date: "1/6/2026", end_date: "2026-06-30") }

    assert_equal("start_date must be a date in YYYY-MM-DD format, got '1/6/2026'.", error.message)
  end

  def test_refuses_a_date_that_does_not_exist
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve(start_date: "2026-02-30", end_date: "2026-03-01") }

    assert_equal("start_date is not a real date: '2026-02-30'.", error.message)
  end

  def test_refuses_a_start_after_the_end
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve(start_date: "2026-06-02", end_date: "2026-06-01") }

    assert_equal("start_date 2026-06-02 is after end_date 2026-06-01.", error.message)
  end

  def test_refuses_a_range_longer_than_the_cap
    error = assert_raises(PostcoAnalytics::RangeTooLargeError) { resolve(start_date: "2025-01-01", end_date: "2026-06-30") }

    assert_equal(
      "Requested range is 546 days. Maximum is 400 days. Narrow the range or use a coarser grain.",
      error.message,
    )
    assert_equal("range_too_large", error.error_code)
  end

  def test_refuses_to_guess_a_missing_zone
    assert_raises(ArgumentError) { TimeRange.resolve(time_zone: nil, relative_range: "this_month") }
  end

  def test_counts_the_points_a_series_would_return
    range = resolve(start_date: "2026-01-15", end_date: "2026-03-14")

    assert_equal(59, range.points_for("day"))
    assert_equal(10, range.points_for("week"))
    assert_equal(3, range.points_for("month"))
    assert_equal(1, range.points_for("total"))
  end

  def test_today_is_the_shops_day
    travel_to(Time.utc(2026, 6, 10, 20)) do
      assert_equal({ start: "2026-06-11", end: "2026-06-11" }, resolve(relative_range: "today").to_h)
    end
  end

  def test_all_time_runs_from_the_first_date_past_the_cap
    travel_to(Time.utc(2026, 6, 10)) do
      range = resolve(relative_range: "all_time", first_date: Date.new(2019, 2, 3))

      assert_equal({ start: "2019-02-03", end: "2026-06-10" }, range.to_h)
    end
  end

  def test_all_time_refuses_to_guess_a_first_date
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { resolve(relative_range: "all_time") }

    assert_equal("all_time isn't available here. Pass start_date and end_date as YYYY-MM-DD.", error.message)
  end

  # Tapir works out these dates itself from this list, so it holds only the ranges it knows.
  def test_the_shared_list_of_relative_ranges_is_unchanged
    assert_equal(13, TimeRange::RELATIVE_RANGES.size)
    refute_includes(TimeRange::RELATIVE_RANGES, "today")
    refute_includes(TimeRange::RELATIVE_RANGES, "all_time")
  end

  def day_range(day, zone)
    date = Date.parse(day)
    PostcoAnalytics::TimeRange.new(start_date: date, end_date: date, time_zone: zone).to_time_range
  end

  # Santiago turns midnight back to 23:00, so 23:30 comes twice on 4 April.
  def test_a_day_holds_the_hour_repeated_at_its_midnight
    first, second = Time.utc(2026, 4, 5, 2, 30), Time.utc(2026, 4, 5, 3, 30)

    [first, second].each { |at| assert(day_range("2026-04-04", "America/Santiago").cover?(at)) }
    [first, second].each { |at| refute(day_range("2026-04-05", "America/Santiago").cover?(at)) }
  end

  # Nuuk skips from 23:00 to midnight, so 28 March has no 23:30.
  def test_a_day_whose_last_hour_is_skipped_stops_at_midnight
    at = Time.utc(2026, 3, 29, 1, 30)

    refute(day_range("2026-03-28", "America/Nuuk").cover?(at))
    assert(day_range("2026-03-29", "America/Nuuk").cover?(at))
  end

  def test_a_day_ends_on_its_own_date_just_before_the_next_begins
    ["Asia/Kuala_Lumpur", "America/Santiago", "America/Nuuk", "America/Havana"].each do |zone|
      (Date.new(2026, 1, 1)..Date.new(2026, 12, 31)).each do |date|
        range = day_range(date.to_s, zone)

        assert_equal(date, range.end.to_date, zone)
        assert_equal(day_range((date + 1).to_s, zone).begin, range.end + Rational(1, 1_000_000_000), "#{zone} #{date}")
      end
    end
  end
end
