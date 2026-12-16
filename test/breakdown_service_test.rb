# frozen_string_literal: true

require "test_helper"

class BreakdownServiceTest < Minitest::Test
  include FakeProductTest

  def breakdown(key, dimension:, time_range: june, **options)
    PostcoAnalytics::BreakdownService.new(
      shop: shop, metric: metric(key), time_range: time_range, dimension: dimension, correlation_id: "req-1", **options,
    ).call
  end

  def record(country, count: 1, **attributes)
    count.times { FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: country, **attributes) }
  end

  def test_ranks_groups_largest_first_and_encodes_each_value_twice
    record("MY", count: 3)
    record("SG", count: 1)
    result = breakdown("fake.orders", dimension: "country")

    assert_equal(
      {
        dimension: "country",
        groups: [
          { group: "MY", value: 3, formatted: "3", currency: nil, exponent: nil },
          { group: "SG", value: 1, formatted: "1", currency: nil, exponent: nil },
        ],
      },
      result[:data],
    )
    assert_equal("total", result[:meta][:grain])
    assert_equal(0, result[:meta][:suppressed_groups])
  end

  def test_breaks_a_money_metric_down_in_the_shops_currency
    record("MY", amount: 2_500)
    group = breakdown("fake.revenue", dimension: "country")[:data][:groups].first

    assert_equal("MYR", group[:currency])
    assert_equal(Money.new(2_500, "MYR").format, group[:formatted])
  end

  def test_caps_the_group_count_and_reports_truncation
    record("MY", count: 2)
    record("SG")
    result = breakdown("fake.orders", dimension: "country", limit: 1)

    assert_equal(["MY"], result[:data][:groups].map { |group| group[:group] })
    assert(result[:meta][:truncated])
  end

  def test_clamps_a_limit_above_the_cap
    101.times { |index| FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "C#{index}") }

    assert_equal(100, breakdown("fake.orders", dimension: "country", limit: 500)[:data][:groups].size)
  end

  def test_refuses_a_limit_below_one
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { breakdown("fake.orders", dimension: "country", limit: "0") }

    assert_equal("limit must be a positive whole number.", error.message)
  end

  def test_refuses_a_dimension_the_metric_does_not_declare
    error = assert_raises(PostcoAnalytics::DimensionNotAllowedError) { breakdown("fake.orders", dimension: "sku") }

    assert_equal("Metric 'fake.orders' cannot be broken down by 'sku'. Supported dimensions are country, status.", error.message)
  end

  def test_refuses_a_metric_not_offered_for_breakdown
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { breakdown("fake.nightly_orders", dimension: "country") }

    assert_equal("Metric 'fake.nightly_orders' cannot be broken down.", error.message)
  end

  def test_applies_filters_before_grouping
    record("MY", status: "completed")
    record("MY", status: "rejected")

    groups = breakdown("fake.orders", dimension: "status", filters: { "status" => ["rejected"] })[:data][:groups]
    assert_equal([["rejected", 1]], groups.map { |group| [group[:group], group[:value]] })
  end

  def test_reports_an_empty_period_with_a_reason
    record("MY")
    result = breakdown("fake.orders", dimension: "country", time_range: range("2026-07-01", "2026-07-31"))

    assert_equal([], result[:data][:groups])
    assert_equal("no_data", result[:meta][:empty_reason])
  end

  def test_splits_money_by_currency_with_each_group_carrying_its_own_code
    record("MY", amount: 1_000, currency: "SGD")
    record("MY", amount: 3_000, currency: "MYR")
    result = breakdown("fake.revenue", dimension: "shop_currency", limit: 1)

    assert_equal(["MYR", "SGD"], result[:data][:groups].map { |group| group[:currency] })
    assert_nil(result[:meta][:currency])
    refute(result[:meta][:truncated])
  end

  def test_refuses_a_money_breakdown_spanning_a_currency_change
    record("MY", currency: "SGD")
    record("SG", currency: "MYR")

    assert_raises(PostcoAnalytics::MixedCurrencyRangeError) { breakdown("fake.revenue", dimension: "country") }
  end

  def test_ranks_ratio_groups_by_their_divided_value
    record("MY", count: 3)
    record("MY", returned: true)
    record("SG", returned: true)
    groups = breakdown("fake.return_rate", dimension: "country")[:data][:groups]

    assert_equal([["SG", 10_000, "100.00%"], ["MY", 2_500, "25.00%"]], groups.map { |group| group.values_at(:group, :value, :formatted) })
  end

  def test_ranks_average_groups_by_their_divided_amount
    record("MY", count: 3, amount: 1_000)
    record("SG", amount: 2_000)
    groups = breakdown("fake.average_order", dimension: "country")[:data][:groups]

    assert_equal([["SG", 2_000], ["MY", 1_000]], groups.map { |group| group.values_at(:group, :value) })
  end

  class Named < FakeProduct::Facts
    def breakdown(dimension:)
      groups, = super
      [groups, groups.keys.to_h { |code| [code.to_sym, { name: "Country #{code}" }] }]
    end
  end

  class Clashing < FakeProduct::Facts
    def breakdown(dimension:)
      groups, = super
      [groups, groups.keys.to_h { |code| [code, { value: "oops" }] }]
    end
  end

  def breakdown_with(reader, dimension: "country")
    catalog = FakeProduct.catalog(definitions: { "x.y" => FakeProduct.definition(dimensions: ["country"], reader: reader.with) })
    PostcoAnalytics::BreakdownService.new(
      shop: shop, metric: catalog.fetch("x.y"), time_range: june, dimension: dimension, correlation_id: "req-1",
    ).call
  end

  def test_finds_attributes_whatever_type_their_keys_are
    record("MY")

    assert_equal("Country MY", breakdown_with(Named)[:data][:groups].first[:name])
  end

  def test_refuses_attributes_that_would_replace_the_figure
    record("MY")

    error = assert_raises(ArgumentError) { breakdown_with(Clashing) }
    assert_match(/x.y: breakdown attributes value would replace the row's own fields/, error.message)
  end

  class ClashingWithComparison < FakeProduct::Facts
    def breakdown(dimension:) = [super.first, { "MY" => { "period_a" => "x" } }]
  end

  def test_refuses_attributes_that_would_replace_a_split_comparisons_figures
    record("MY")

    error = assert_raises(ArgumentError) { breakdown_with(ClashingWithComparison) }
    assert_match(/breakdown attributes period_a would replace/, error.message)
  end
end
