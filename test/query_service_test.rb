# frozen_string_literal: true

require "test_helper"

class QueryServiceTest < Minitest::Test
  include FakeProductTest

  def query(key, time_range: june, **options)
    PostcoAnalytics::QueryService.new(
      shop: shop, metric: metric(key), time_range: time_range, correlation_id: "req-1", **options,
    ).call
  end

  def seed_june
    FakeProduct.record(shop: shop, at: at("2026-05-20 10:00"))
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 4_000)
    FakeProduct.record(shop: shop, at: at("2026-06-20 10:00"), amount: 6_000, returned: true)
  end

  def test_returns_a_total_with_a_machine_number_and_a_display_string
    seed_june

    travel_to(Time.utc(2026, 7, 5, 4)) do
      result = query("fake.orders")

      assert_equal({ value: 2, formatted: "2", currency: nil, exponent: nil }, result[:data][:total])
      assert_equal(
        {
          metric_key: "fake.orders",
          definition_version: "2026-12-14.1",
          time_basis: "placed_at",
          time_zone: "Asia/Kuala_Lumpur",
          currency: nil,
          unit: "count",
          effective_range: { start: "2026-06-01", end: "2026-06-30" },
          grain: "total",
          as_of: "2026-07-05T04:00:00Z",
          freshness: { basis: "live", max_staleness_seconds: 0, next_refresh_at: nil },
          row_count: 1,
          truncated: false,
          suppressed_groups: 0,
          excluded_fields: [],
          empty_reason: nil,
          correlation_id: "req-1",
        },
        result[:meta],
      )
    end
  end

  def test_formats_money_in_the_currency_the_range_was_recorded_in
    seed_june
    result = query("fake.revenue")

    assert_equal(10_000, result[:data][:total][:value])
    assert_equal(Money.new(10_000, "MYR").format, result[:data][:total][:formatted])
    assert_equal("MYR", result[:meta][:currency])
    assert_equal("minor_currency_units", result[:meta][:unit])
  end

  def test_returns_a_zero_filled_series_at_day_grain
    seed_june
    result = query("fake.orders", grain: "day")

    assert_equal(30, result[:data][:series].size)
    assert_equal(2, result[:data][:series].sum { |point| point[:value] })
    assert_equal({ period: "2026-06-10", value: 1, formatted: "1", currency: nil, exponent: nil }, result[:data][:series][9])
    assert_equal(30, result[:meta][:row_count])
    assert_equal("day", result[:meta][:grain])
  end

  def test_treats_a_blank_grain_as_total
    seed_june

    assert(query("fake.orders", grain: "")[:data].key?(:total))
  end

  def test_refuses_an_unknown_grain
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { query("fake.orders", grain: "hour") }

    assert_equal("Unknown grain 'hour'. Valid values are total, day, week, month.", error.message)
  end

  def test_refuses_a_grain_the_metric_does_not_support
    error = assert_raises(PostcoAnalytics::GrainNotSupportedError) { query("fake.nightly_orders", grain: "day") }

    assert_equal("Metric 'fake.nightly_orders' does not support grain 'day'. Supported grains are total.", error.message)
  end

  def test_reports_the_grain_before_the_filter_when_both_are_wrong
    assert_raises(PostcoAnalytics::GrainNotSupportedError) do
      query("fake.nightly_orders", grain: "day", filters: { "colour" => ["red"] })
    end
  end

  def test_refuses_a_filter_the_metric_does_not_accept
    assert_raises(PostcoAnalytics::FilterNotAllowedError) { query("fake.revenue", filters: { "status" => ["completed"] }) }
  end

  def test_applies_an_accepted_filter
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "SG")
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), country: "MY")

    assert_equal(1, query("fake.orders", filters: { "country" => ["sg"] })[:data][:total][:value])
  end

  def test_refuses_a_metric_not_offered_for_query
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { query("fake.customers") }

    assert_match(/is defined for records, which this API does not serve yet/, error.message)
  end

  def test_distinguishes_a_period_before_onboarding_from_a_quiet_one
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"))

    assert_equal("range_before_onboarding", query("fake.orders", time_range: range("2026-05-01", "2026-05-31"))[:meta][:empty_reason])
    assert_equal("no_data", query("fake.orders", time_range: range("2026-07-01", "2026-07-31"))[:meta][:empty_reason])
  end

  def test_reports_before_onboarding_when_the_shop_has_no_data_at_all
    assert_equal("range_before_onboarding", query("fake.orders")[:meta][:empty_reason])
  end

  def test_reports_no_data_without_a_data_start
    catalog = FakeProduct.catalog(
      definitions: FakeProduct::DEFINITIONS.slice("fake.orders"), data_start: nil, data_start_name: nil,
    )
    result = PostcoAnalytics::QueryService.new(
      shop: shop, metric: catalog.fetch("fake.orders"), time_range: june, correlation_id: "req-1",
    ).call

    assert_equal("no_data", result[:meta][:empty_reason])
  end

  def test_reports_the_registered_freshness_of_a_nightly_metric
    assert_equal("nightly_rollup", query("fake.nightly_orders")[:meta][:freshness][:basis])
  end

  def test_answers_a_ratio_divided_once
    seed_june
    result = query("fake.return_rate")

    assert_equal({ value: 5000, formatted: "50.00%", currency: nil, exponent: 4 }, result[:data][:total])
    assert_nil(result[:meta][:empty_reason])
    assert_nil(result[:meta][:currency])
  end

  def test_a_ratio_with_nothing_to_divide_by_is_empty
    FakeProduct.record(shop: shop, at: at("2026-05-20 10:00"))
    result = query("fake.return_rate")

    assert_equal(0, result[:data][:total][:value])
    assert_equal("no_data", result[:meta][:empty_reason])
  end

  def test_a_real_zero_ratio_is_not_empty
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"))

    assert_nil(query("fake.return_rate")[:meta][:empty_reason])
  end

  def test_a_ratio_series_divides_each_bucket_on_its_own
    seed_june
    series = query("fake.return_rate", grain: "month")[:data][:series]

    assert_equal([{ period: "2026-06-01", value: 5000, formatted: "50.00%", currency: nil, exponent: 4 }], series)
  end

  def test_an_average_divides_the_summed_parts_of_each_bucket
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 1_000)
    FakeProduct.record(shop: shop, at: at("2026-06-10 11:00"), amount: 2_000)
    FakeProduct.record(shop: shop, at: at("2026-06-20 10:00"), amount: 6_000)

    total = query("fake.average_order")
    series = query("fake.average_order", grain: "month")[:data][:series]

    assert_equal(3_000, total[:data][:total][:value])
    assert_equal("MYR", total[:meta][:currency])
    assert_equal([3_000], series.map { |point| point[:value] })
  end

  def test_an_average_series_leaves_quiet_days_empty
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 1_000)

    result = query("fake.average_order", grain: "day")
    series = result[:data][:series]

    assert_equal(1_000, series.find { |point| point[:period] == "2026-06-10" }[:value])
    assert_equal(0, series.find { |point| point[:period] == "2026-06-11" }[:value])
    assert_nil(result[:meta][:empty_reason])
  end

  def test_an_average_series_over_a_quiet_range_is_empty
    FakeProduct.record(shop: shop, at: at("2026-05-20 10:00"))
    result = query("fake.average_order", grain: "week")

    assert(result[:data][:series].all? { |point| point[:value].zero? })
    assert_equal("no_data", result[:meta][:empty_reason])
  end

  def test_a_plain_average_series_divides_each_bucket_and_leaves_quiet_ones_empty
    [["2026-04-10 10:00", 5], ["2026-04-20 10:00", 4], ["2026-06-10 10:00", 3]].each do |local, stars|
      FakeProduct.record(shop: shop, at: at(local), amount: stars)
    end
    result = query("fake.rating", time_range: range("2026-04-01", "2026-06-30"), grain: "month")

    assert_equal(["4.5", nil, "3.0"], result[:data][:series].map { |point| point[:formatted] })
  end

  def test_a_plain_average_over_a_quiet_range_has_no_figure
    FakeProduct.record(shop: shop, at: at("2026-05-20 10:00"), amount: 5)
    result = query("fake.rating")

    assert_equal({ value: nil, formatted: nil, currency: nil, exponent: 1 }, result[:data][:total])
    assert_equal("no_data", result[:meta][:empty_reason])
  end

  def test_refuses_all_time_on_a_metric_that_does_not_offer_it
    all_time = PostcoAnalytics::TimeRange.resolve(time_zone: ZONE, relative_range: "all_time", first_date: Date.new(2020, 1, 1))

    ["total", "day"].each do |grain|
      error = assert_raises(PostcoAnalytics::InvalidArgumentError) { query("fake.orders", time_range: all_time, grain: grain) }

      assert_match(/\AMetric 'fake.orders' doesn't offer all_time/, error.message)
    end
  end
end
