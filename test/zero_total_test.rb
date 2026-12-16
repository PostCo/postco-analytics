# frozen_string_literal: true

require "test_helper"

# A total that really is zero is an answer; only a period no rows matched has no data.
class ZeroTotalTest < Minitest::Test
  include FakeProductTest

  # Signed amounts, so a period's rows can add up to 0.
  class Net < FakeProduct::Facts
    def self.validate_options!(_options) = nil

    private

    def value_of(rows) = figure(rows.sum { |row| counted(row.amount) }, rows.size)
    def counted(amount) = amount
    def figure(amount, rows) = PostcoAnalytics::Sum.new(amount: amount, rows: rows)
  end

  # Amounts added only: a refund counts as 0.
  class Added < Net
    private

    def counted(amount) = [amount, 0].max
  end

  # Answers every bucket itself, without DailyRollup.
  class NetSeries < Net
    def series
      days = daily
      (time_range.start_date..time_range.end_date).index_with { |day| days.fetch(day, 0) }
    end
  end

  # Doesn't opt in: a plain Integer, as on v0.2.0.
  class PlainNet < Net
    private

    def figure(amount, _rows) = amount
  end

  def self.money(reader, **overrides)
    FakeProduct.definition(unit: "minor_currency_units", dimensions: ["country"], reader: reader, **overrides)
  end

  CATALOG = FakeProduct.catalog(
    definitions: {
      "fake.net" => money(Net.with, additive: true),
      "fake.added" => money(Added.with, additive: true),
      "fake.plain_net" => money(PlainNet.with, additive: true),
      "fake.net_series" => money(NetSeries.with, grains: ["total", "day"]),
    },
    data_start: nil,
    data_start_name: nil,
  )

  def catalog = CATALOG

  def query(key, time_range: june, **options)
    PostcoAnalytics::QueryService.new(
      shop: shop, metric: metric(key), time_range: time_range, correlation_id: "req-1", **options,
    ).call
  end

  def compare(key, **options)
    PostcoAnalytics::ComparisonService.new(
      shop: shop, metric: metric(key), period_a: range("2026-05-01", "2026-05-31"), period_b: june,
      correlation_id: "req-1", **options,
    ).call
  end

  def breakdown(key)
    PostcoAnalytics::BreakdownService.new(
      shop: shop, metric: metric(key), time_range: june, dimension: "country", correlation_id: "req-1",
    ).call
  end

  def empty_reason(result) = result[:meta][:empty_reason]

  def seed_offsetting(first: "2026-06-10 10:00", second: "2026-06-10 15:00")
    FakeProduct.record(shop: shop, at: at(first), amount: 1_000)
    FakeProduct.record(shop: shop, at: at(second), amount: -1_000)
  end

  def test_amounts_that_cancel_out_are_a_total_of_zero
    seed_offsetting(second: "2026-06-20 10:00")
    result = query("fake.net")

    assert_equal(0, result[:data][:total][:value])
    assert_nil(empty_reason(result))
  end

  def test_amounts_that_cancel_out_on_one_day_are_a_series_of_zeros
    seed_offsetting

    ["day", "week", "month"].each do |grain|
      result = query("fake.net", grain: grain)

      assert_equal([0], result[:data][:series].map { |point| point[:value] }.uniq, grain)
      assert_nil(empty_reason(result), grain)
    end
  end

  def test_a_reader_answering_its_own_series_can_report_a_real_zero
    seed_offsetting

    assert_nil(empty_reason(query("fake.net_series", grain: "day")))
  end

  def test_one_sided_money_is_a_total_of_zero
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: -1_000)
    result = query("fake.added")

    assert_equal(0, result[:data][:total][:value])
    assert_nil(empty_reason(result))
  end

  def test_a_comparison_of_a_real_zero_with_a_period_without_rows_has_data
    seed_offsetting
    result = compare("fake.net")

    assert_equal([0, 0], [result[:data][:period_a][:value], result[:data][:period_b][:value]])
    assert_nil(empty_reason(result))
  end

  def test_a_split_comparison_of_blank_rows_that_cancel_out_has_data
    [1_000, -1_000].each { |amount| FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: amount, country: nil) }
    result = compare("fake.net", dimension: "country")

    assert_empty(result[:data][:groups])
    assert_nil(empty_reason(result))
  end

  def test_a_plain_zero_still_has_no_data
    seed_offsetting

    assert_equal("no_data", empty_reason(query("fake.plain_net")))
    assert_equal("no_data", empty_reason(query("fake.plain_net", grain: "day")))
    assert_equal("no_data", empty_reason(compare("fake.plain_net")))
  end

  def test_a_sum_answers_exactly_what_a_plain_amount_does
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: 500)
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 1_500, country: "SG")
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), amount: -200)

    travel_to(Time.utc(2026, 7, 5, 4)) do
      [:query, :compare].each do |operation|
        [{}, operation == :query ? { grain: "week" } : { dimension: "country" }].each do |options|
          plain = send(operation, "fake.plain_net", **options)
          sum = send(operation, "fake.net", **options)

          assert_equal(plain[:data], sum[:data])
          assert_equal(plain[:meta].except(:metric_key), sum[:meta].except(:metric_key))
        end
      end
      assert_equal(breakdown("fake.plain_net")[:data], breakdown("fake.net")[:data])
    end
  end

  def test_a_period_without_rows_still_has_no_data
    CATALOG.all.each do |metric|
      assert_equal("no_data", empty_reason(query(metric.key)), metric.key)
      assert_equal("no_data", empty_reason(query(metric.key, grain: "day")), metric.key)
      assert_equal("no_data", empty_reason(compare(metric.key)), metric.key)
      assert_equal("no_data", empty_reason(compare(metric.key, dimension: "country")), metric.key)
    end
  end
end
