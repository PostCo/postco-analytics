# frozen_string_literal: true

require "test_helper"

class ComparisonServiceTest < Minitest::Test
  include FakeProductTest

  def compare(key, period_a:, period_b:, **options)
    PostcoAnalytics::ComparisonService.new(
      shop: shop, metric: metric(key), period_a: period_a, period_b: period_b, correlation_id: "req-1", **options,
    ).call
  end

  def may = range("2026-05-01", "2026-05-31")

  def seed
    FakeProduct.record(shop: shop, at: at("2026-04-02 10:00"))
    FakeProduct.record(shop: shop, at: at("2026-06-05 10:00"), country: "MY", amount: 10_000)
    FakeProduct.record(shop: shop, at: at("2026-06-25 10:00"), country: "SG", amount: 10_000)
  end

  def test_returns_both_periods_side_by_side_with_the_difference
    seed
    travel_to(Time.utc(2026, 8, 1)) do
      result = compare("fake.orders", period_a: may, period_b: june)

      assert_equal({ range: { start: "2026-05-01", end: "2026-05-31" }, value: 0, formatted: "0", currency: nil, exponent: nil }, result[:data][:period_a])
      assert_equal(2, result[:data][:period_b][:value])
      assert_equal({ value: 2, formatted: "2", currency: nil, exponent: nil }, result[:data][:absolute_change])
      assert_equal(
        { period_a: { start: "2026-05-01", end: "2026-05-31" }, period_b: { start: "2026-06-01", end: "2026-06-30" } },
        result[:meta][:effective_range],
      )
    end
  end

  def test_reports_relative_change_as_a_ratio_and_a_formatted_percentage
    seed
    result = compare("fake.orders", period_a: june, period_b: range("2026-06-01", "2026-06-11"))

    assert_equal(-0.5, result[:data][:relative_change])
    assert_equal("-50.0%", result[:data][:relative_change_formatted])
  end

  def test_returns_a_null_relative_change_when_the_earlier_period_is_zero
    seed
    result = compare("fake.orders", period_a: may, period_b: june)

    assert_nil(result[:data][:relative_change])
    assert_nil(result[:data][:relative_change_formatted])
  end

  # As the Order Editing and Upsell dashboards do: a rise is positive whatever it rises from.
  def test_divides_by_the_size_of_a_negative_earlier_period
    { 100 => [2.0, "+200.0%"], -50 => [0.5, "+50.0%"], -150 => [-0.5, "-50.0%"] }.each do |later, (relative, formatted)|
      FakeProduct.reset!
      FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: -100)
      FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: later)
      result = compare("fake.revenue", period_a: may, period_b: june, dimension: "country")

      [result[:data], result[:data][:groups].first].each do |change|
        assert_equal(relative, change[:relative_change])
        assert_equal(formatted, change[:relative_change_formatted])
      end
    end
  end

  def test_formats_a_negative_money_change_in_the_shops_currency
    seed
    result = compare("fake.revenue", period_a: june, period_b: range("2026-07-01", "2026-07-30"))

    assert_equal(-20_000, result[:data][:absolute_change][:value])
    assert_equal(Money.new(-20_000, "MYR").format, result[:data][:absolute_change][:formatted])
  end

  def test_is_silent_when_the_comparison_is_clean
    seed
    travel_to(Time.utc(2026, 8, 1)) do
      result = compare("fake.orders", period_a: range("2026-06-11", "2026-06-20"), period_b: range("2026-06-21", "2026-06-30"))

      assert(result[:data].key?(:comparability_note))
      assert_nil(result[:data][:comparability_note])
    end
  end

  def test_flags_periods_of_unequal_length
    seed
    travel_to(Time.utc(2026, 8, 1)) do
      note = compare("fake.orders", period_a: may, period_b: june)[:data][:comparability_note]

      assert_equal("The periods are of unequal length: A covers 31 days, B covers 30 days.", note)
    end
  end

  def test_flags_a_calendar_period_that_has_not_finished
    seed
    travel_to(ActiveSupport::TimeZone[FakeProductTest::ZONE].parse("2026-06-15 12:00")) do
      this_month = PostcoAnalytics::TimeRange.resolve(time_zone: FakeProductTest::ZONE, relative_range: "this_month")
      note = compare("fake.orders", period_a: range("2026-05-01", "2026-05-15"), period_b: this_month)[:data][:comparability_note]

      assert_equal("Period B is incomplete: 15 of 30 days have elapsed.", note)
    end
  end

  def test_says_a_period_ending_today_may_still_be_incomplete
    seed
    travel_to(ActiveSupport::TimeZone[FakeProductTest::ZONE].parse("2026-06-30 12:00")) do
      note = compare("fake.orders", period_a: range("2026-05-01", "2026-05-30"), period_b: june)[:data][:comparability_note]

      assert_equal("Period B runs to today and may be incomplete.", note)
    end
  end

  def test_flags_a_period_that_starts_before_the_shops_first_data
    seed
    travel_to(Time.utc(2026, 8, 1)) do
      note = compare("fake.orders", period_a: range("2026-03-01", "2026-03-31"), period_b: range("2026-05-01", "2026-05-31"))[:data][:comparability_note]

      assert_equal(
        "Period A starts before this retailer's first order on 2026-04-02, so it covers time with no data.",
        note,
      )
    end
  end

  def test_refuses_a_pair_given_later_period_first
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { compare("fake.orders", period_a: june, period_b: may) }

    assert_match(/period_a starts 2026-06-01 and period_b starts 2026-05-01; swap them./, error.message)
  end

  def test_compares_group_by_group_ranked_by_the_later_period
    seed
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), country: "TH")
    result = compare("fake.orders", period_a: may, period_b: june, dimension: "country")

    assert_equal(["MY", "SG", "TH"], result[:data][:groups].map { |group| group[:group] })
    assert_equal({ value: -1, formatted: "-1", currency: nil, exponent: nil }, result[:data][:groups].last[:absolute_change])
    assert_equal(1, result[:data][:period_a][:value])
    assert_equal(2, result[:data][:period_b][:value])
    assert_equal("country", result[:data][:dimension])
  end

  # Names each country, with how it is written now in the later period. TH has no name.
  class NamedCountries < FakeProduct::Facts
    NAMES = { "MY" => "Malaysia", "SG" => "Singapore" }.freeze

    def breakdown(dimension:)
      groups, = super
      attributes = NAMES.slice(*groups.keys).transform_values { |name| { name: name, as_of: time_range.end_date.to_s } }
      [groups, attributes]
    end
  end

  NAMED = FakeProduct.catalog(
    definitions: { "fake.named" => FakeProduct.definition(dimensions: ["country"], reader: NamedCountries.with) },
  )

  def test_a_split_carries_each_groups_attributes_as_a_breakdown_does
    { "MY" => ["2026-05-10", "2026-06-10", "2026-06-11"], "SG" => ["2026-05-10"], "TH" => ["2026-06-10"] }
      .each { |country, days| days.each { |day| FakeProduct.record(shop: shop, at: at("#{day} 10:00"), country: country) } }
    groups = PostcoAnalytics::ComparisonService.new(
      shop: shop, metric: NAMED.fetch("fake.named"), period_a: may, period_b: june, dimension: "country", correlation_id: "req-1",
    ).call[:data][:groups]

    assert_equal(
      {
        group: "MY",
        period_a: { value: 1, formatted: "1", currency: nil, exponent: nil },
        period_b: { value: 2, formatted: "2", currency: nil, exponent: nil },
        absolute_change: { value: 1, formatted: "1", currency: nil, exponent: nil },
        relative_change: 1.0,
        relative_change_formatted: "+100.0%",
        name: "Malaysia",
        as_of: "2026-06-30",
      },
      groups.first,
    )
    assert_equal({ "MY" => "Malaysia", "TH" => nil, "SG" => "Singapore" }, groups.to_h { |group| [group[:group], group[:name]] })
    assert_equal("2026-05-31", groups.last[:as_of])
    refute(groups.second.key?(:name))
  end

  def test_truncates_groups_to_the_limit
    seed
    result = compare("fake.orders", period_a: may, period_b: june, dimension: "country", limit: 1)

    assert_equal(1, result[:data][:groups].size)
    assert(result[:meta][:truncated])
  end

  def test_refuses_a_shop_currency_split
    error = assert_raises(PostcoAnalytics::DimensionNotAllowedError) do
      compare("fake.revenue", period_a: may, period_b: june, dimension: "shop_currency")
    end

    assert_match(/Comparing periods split by 'shop_currency' is not meaningful/, error.message)
  end

  def test_refuses_two_periods_in_different_currencies
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), currency: "SGD")
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), currency: "MYR")

    error = assert_raises(PostcoAnalytics::MixedCurrencyRangeError) { compare("fake.revenue", period_a: may, period_b: june) }
    assert_equal(
      "The two periods are in different shop currencies (MYR and SGD), so the change between them is not an " \
        "amount of money. Compare periods that fall on the same side of the currency change.",
      error.message,
    )
  end

  def test_refuses_a_metric_not_offered_for_comparison
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { compare("fake.return_rate", period_a: may, period_b: june) }

    assert_equal("Metric 'fake.return_rate' cannot be compared across periods.", error.message)
  end

  def test_compares_two_averages_as_an_amount_of_money
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: 1_000)
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 3_000)
    result = compare("fake.average_order", period_a: may, period_b: june)

    assert_equal(1_000, result[:data][:period_a][:value])
    assert_equal(3_000, result[:data][:period_b][:value])
    assert_equal(2_000, result[:data][:absolute_change][:value])
    assert_equal("MYR", result[:data][:absolute_change][:currency])
  end

  def test_a_grouped_average_reports_the_metrics_own_total
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "MY", amount: 1_000)
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), country: "MY", amount: 1_000)
    FakeProduct.record(shop: shop, at: at("2026-06-12 10:00"), country: "MY", amount: 1_000)
    FakeProduct.record(shop: shop, at: at("2026-06-13 10:00"), country: "SG", amount: 5_000)
    result = compare("fake.average_order", period_a: may, period_b: june, dimension: "country")

    assert_equal(2_000, result[:data][:period_b][:value])
    assert_equal([["SG", 5_000], ["MY", 1_000]], result[:data][:groups].map { |group| [group[:group], group[:period_b][:value]] })
  end

  # Ranking drops a blank group; the headline still counts the rows in it.
  def test_a_split_does_not_change_the_headline
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "MY")
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), country: "")
    split = compare("fake.orders", period_a: may, period_b: june, dimension: "country")
    plain = compare("fake.orders", period_a: may, period_b: june)

    assert_equal(["MY"], split[:data][:groups].map { |group| group[:group] })
    assert_equal(2, split[:data][:period_b][:value])
    assert_equal(plain[:data].slice(:period_a, :period_b, :absolute_change, :relative_change), split[:data].slice(:period_a, :period_b, :absolute_change, :relative_change))
  end

  def test_a_split_whose_rows_are_all_blank_is_not_reported_as_no_data
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), country: nil, amount: 5_000)
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "", amount: 10_000)
    split = compare("fake.revenue", period_a: may, period_b: june, dimension: "country")

    assert_empty(split[:data][:groups])
    assert_equal(5_000, split[:data][:period_a][:value])
    assert_equal(10_000, split[:data][:period_b][:value])
    assert_equal(0, split[:meta][:row_count])
    assert_nil(split[:meta][:empty_reason])
  end

  def test_a_split_of_two_empty_periods_reports_no_data
    FakeProduct.record(shop: shop, at: at("2026-04-02 10:00"))
    split = compare("fake.revenue", period_a: may, period_b: june, dimension: "country")

    assert_empty(split[:data][:groups])
    assert_equal("no_data", split[:meta][:empty_reason])
  end

  def test_a_split_with_data_in_one_period_matches_the_unsplit_comparison
    FakeProduct.record(shop: shop, at: at("2026-04-02 10:00"))

    ["2026-05-10 10:00", "2026-06-10 10:00"].each do |time|
      FakeProduct.record(shop: shop, at: at(time), country: nil)
      split = compare("fake.orders", period_a: may, period_b: june, dimension: "country")
      plain = compare("fake.orders", period_a: may, period_b: june)
      headline = [:period_a, :period_b, :absolute_change, :relative_change]

      assert_equal(plain[:data].slice(*headline), split[:data].slice(*headline))
      assert_nil(plain[:meta][:empty_reason])
      assert_nil(split[:meta][:empty_reason])
      FakeProduct.facts.pop
    end
  end

  # As Tapir does for any zero base: the absolute change is shown, the relative change is not.
  def test_an_average_compared_with_a_period_without_orders_changes_from_zero
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 3_000)
    result = compare("fake.average_order", period_a: may, period_b: june)

    assert_equal(0, result[:data][:period_a][:value])
    assert_equal(3_000, result[:data][:absolute_change][:value])
    assert(result[:data].key?(:relative_change))
    assert_nil(result[:data][:relative_change])
  end

  def test_a_split_whose_groups_cancel_out_is_not_reported_as_no_data
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "MY", amount: 500)
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), country: "SG", amount: -500)
    split = compare("fake.revenue", period_a: may, period_b: june, dimension: "country")

    assert_equal(["MY", "SG"], split[:data][:groups].map { |group| group[:group] })
    assert_equal(0, split[:data][:period_b][:value])
    assert_nil(split[:meta][:empty_reason])
  end

  def test_an_average_split_whose_rows_are_all_blank_is_not_reported_as_no_data
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: nil, amount: 5_000)
    split = compare("fake.average_order", period_a: may, period_b: june, dimension: "country")

    assert_empty(split[:data][:groups])
    assert_equal(5_000, split[:data][:period_b][:value])
    assert_nil(split[:meta][:empty_reason])
  end

  def rate(local, stars, country: "MY")
    FakeProduct.record(shop: shop, at: at(local), amount: stars, country: country)
  end

  def test_compares_two_averages_as_the_merchant_sees_them
    rate("2026-05-10 10:00", 5)
    rate("2026-05-11 10:00", 4)
    rate("2026-06-10 10:00", 4)
    result = compare("fake.rating", period_a: may, period_b: june)

    assert_equal("4.5", result[:data][:period_a][:formatted])
    assert_equal({ value: -5, formatted: "-0.5", currency: nil, exponent: 1 }, result[:data][:absolute_change])
    assert_equal("-11.1%", result[:data][:relative_change_formatted])
  end

  # A month without reviews has no rating, so the next month did not rise from 0.
  def test_an_average_has_no_change_from_or_to_a_period_without_rows
    rate("2026-06-10 10:00", 4)

    [[may, june], [june, range("2026-07-01", "2026-07-31")]].each do |period_a, period_b|
      result = compare("fake.rating", period_a: period_a, period_b: period_b, dimension: "country")

      [result[:data], result[:data][:groups].first].each do |change|
        assert_equal([nil, nil, nil], change.values_at(:absolute_change, :relative_change, :relative_change_formatted))
      end
      assert_nil(result[:meta][:empty_reason])
    end
  end

  def test_an_average_split_handles_a_group_in_only_one_period
    rate("2026-05-10 10:00", 5, country: "MY")
    rate("2026-06-10 10:00", 4, country: "SG")
    groups = compare("fake.rating", period_a: may, period_b: june, dimension: "country")[:data][:groups]

    assert_equal(["SG", "MY"], groups.map { |group| group[:group] })
    assert_equal([nil, nil], groups.map { |group| group[:absolute_change] })
    assert_equal([[nil, "4.0"], ["5.0", nil]], groups.map { |group| [group[:period_a][:formatted], group[:period_b][:formatted]] })
  end

  def test_two_periods_without_rows_compare_as_no_data
    result = compare("fake.rating", period_a: range("2026-05-01", "2026-05-31"), period_b: june)

    assert_equal([nil, nil], result[:data].values_at(:period_a, :period_b).map { |side| side[:value] })
    assert_nil(result[:data][:absolute_change])
    refute_nil(result[:meta][:empty_reason])
  end

  def test_an_average_split_over_the_group_cap_keeps_both_periods_of_each_group
    ("AA".."EZ").first(130).each_with_index do |code, index|
      rate("2026-05-10 10:00", 5, country: code)
      rate("2026-06-10 10:00", index < 100 ? 4 : 5, country: code)
    end
    result = compare("fake.rating", period_a: may, period_b: june, dimension: "country", limit: 100)

    assert_equal([50], result[:data][:groups].map { |group| group[:period_a][:value] }.uniq)
    assert(result[:meta][:truncated])
  end

  # The busiest 100 of each month differ, so a cap per month would show May as 0 for a group June keeps.
  def test_a_split_over_the_group_cap_keeps_both_periods_of_each_group
    ("AA".."EZ").first(130).each_with_index do |code, index|
      FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: 1_000 + index, country: code)
      FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 2_000 - index, country: code)
    end

    { "fake.orders" => 1, "fake.revenue" => 1_000, "fake.average_order" => 1_000 }.each do |key, least|
      result = compare(key, period_a: may, period_b: june, dimension: "country", limit: 100)
      groups = result[:data][:groups]

      assert_equal(100, groups.size)
      assert_operator(groups.map { |group| group[:period_a][:value] }.min, :>=, least, key)
      assert_equal(130, result[:data][:period_a][:value]) if key == "fake.orders"
      assert(result[:meta][:truncated])
    end
  end

  def test_refuses_an_all_time_period
    all_time = PostcoAnalytics::TimeRange.resolve(time_zone: ZONE, relative_range: "all_time", first_date: Date.new(2020, 1, 1))
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { compare("fake.rating", period_a: all_time, period_b: june) }

    assert_match(/\Aperiod_a can't be all_time/, error.message)
  end

  CHANGES = FakeProduct.catalog(
    definitions: {
      "fake.change" => FakeProduct.definition(
        dimensions: ["country"], reader: FakeProduct::Facts.with(aggregate: :sum, accepted_filters: ["country"]),
      ),
    },
  )

  # The minus sign sits ahead of the digits, whatever length they are. A count of 240 falling to 0 is -240.
  def test_a_fall_in_a_count_reads_with_its_minus_sign_in_total_and_in_groups
    { 99 => "-99", 100 => "-100", 240 => "-240", 1_000 => "-1,000", 123_456 => "-123,456" }.each do |earlier, formatted|
      FakeProduct.reset!
      FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: earlier)
      change = { value: -earlier, formatted: formatted, currency: nil, exponent: nil }
      total = compare_change

      assert_equal(change, total[:data][:absolute_change], formatted)
      assert_equal("-100.0%", total[:data][:relative_change_formatted])
      assert_equal(change, compare_change(dimension: "country")[:data][:groups].first[:absolute_change], formatted)
    end
  end

  def test_a_fall_in_an_average_reads_with_its_minus_sign
    FakeProduct.record(shop: shop, at: at("2026-05-10 10:00"), amount: 240)
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), amount: 0)
    result = compare("fake.rating", period_a: may, period_b: june)

    assert_equal({ value: -2_400, formatted: "-240.0", currency: nil, exponent: 1 }, result[:data][:absolute_change])
  end

  private

  def compare_change(**options)
    PostcoAnalytics::ComparisonService.new(
      shop: shop, metric: CHANGES.fetch("fake.change"), period_a: may, period_b: june, correlation_id: "req-1", **options,
    ).call
  end
end
