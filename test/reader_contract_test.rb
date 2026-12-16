# frozen_string_literal: true

require "test_helper"

# The fake product's readers pass the kit a product runs.
class ReaderContractTest < Minitest::Test
  include PostcoAnalytics::ReaderContract

  def before_setup
    super
    FakeProduct.reset!
  end

  def reader_contract_catalog = FakeProduct::CATALOG

  def reader_contract_shop(time_zone:)
    FakeProduct::Shop.new(id: rand(1_000_000), time_zone: time_zone, currency: "MYR")
  end

  def reader_contract_seed_blank(metric, dimension, shop, at:)
    return if dimension == "status"

    reader_contract_seed(metric, shop, at: at, country: nil)
  end

  def reader_contract_seed(metric, shop, at:, **options)
    FakeProduct.record(shop: shop, at: at, amount: 1_500, returned: true, **options)

    case metric.key
    when "fake.revenue" then 1_500
    when "fake.average_order", "fake.rating" then PostcoAnalytics::Fraction.new(numerator: 1_500, denominator: 1)
    when "fake.return_rate" then PostcoAnalytics::Fraction.new(numerator: 1, denominator: 1)
    else 1
    end
  end

  def reader_contract_filter_value(_metric, key, shop:)
    { "country" => "my", "status" => "completed" }.fetch(key)
  end

  def reader_contract_filter_miss(_metric, key, shop:)
    { "country" => "SG", "status" => "rejected" }.fetch(key)
  end
end

# A reader that cuts days at UTC midnight fails the kit's day-boundary check.
class ReaderContractCatchesTest < Minitest::Test
  class UtcDays < FakeProduct::Facts
    private

    def rows
      first = time_range.start_date.to_time(:utc)
      last = (time_range.end_date + 1).to_time(:utc)
      FakeProduct.facts.select { |fact| fact.shop.equal?(shop) && fact.at >= first && fact.at < last }
    end
  end

  class BrokenProduct < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: { "fake.orders" => FakeProduct.definition(operations: [:query], reader: UtcDays.with) },
      )
    end
  end

  # Kept out of the suite's own run: it is only here to be run below.
  Minitest::Runnable.runnables.delete(BrokenProduct)

  # Stamps each fact with the date of the time it is given, as a product's rollup job would.
  class StampedDays < ReaderContractTest
    def reader_contract_seed(metric, shop, at:, **options)
      super(metric, shop, at: at.to_date.in_time_zone(shop.time_zone), **options)
    end
  end

  Minitest::Runnable.runnables.delete(StampedDays)

  def test_the_repeated_hour_is_seeded_at_a_time_in_the_shops_zone
    result = StampedDays.new("test_reader_contract_counts_the_hour_repeated_at_midnight_on_its_own_day").run

    assert_predicate(result, :passed?, result.failures.map(&:message).join("\n"))
  end

  def test_a_reader_cutting_days_in_utc_fails_the_day_boundary_check
    result = BrokenProduct.new("test_reader_contract_counts_each_day_in_the_shops_time_zone").run

    refute(result.passed?)
    assert_match(/fake.orders in Asia\/Kuala_Lumpur/, result.failures.first.message)
  end

  class AdditiveAverage < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: {
          "fake.average_order" => FakeProduct.definition(
            unit: "minor_currency_units", operations: [:query], additive: true,
            reader: FakeProduct::Facts.with(aggregate: :average),
          ),
        },
      )
    end
  end

  Minitest::Runnable.runnables.delete(AdditiveAverage)

  def test_an_average_marked_additive_fails_the_sum_check
    result = AdditiveAverage.new("test_reader_contract_series_adds_up_to_the_total_for_an_additive_metric").run

    refute(result.passed?)
    assert_match(/fake.average_order: the day series does not add up to the total/, result.failures.first.message)
  end

  # Divides each day itself, so the rollup adds averages together.
  class DividedDays < FakeProduct::Facts
    def daily
      super.transform_values { |fraction| PostcoAnalytics::Value.integer(fraction, unit: metric.unit) }
    end
  end

  class DividedAverage < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: {
          "fake.average_order" => FakeProduct.definition(
            unit: "minor_currency_units", operations: [:query], reader: DividedDays.with(aggregate: :average),
          ),
        },
      )
    end
  end

  Minitest::Runnable.runnables.delete(DividedAverage)

  def test_an_average_divided_per_day_fails_the_month_check
    result = DividedAverage.new("test_reader_contract_month_bucket_matches_the_total_within_one_month").run

    refute(result.passed?)
    assert_match(/fake.average_order: the month bucket differs from the total/, result.failures.first.message)
  end

  # Total is cut at the shop's midnight; the day series at UTC midnight.
  class UtcSeries < FakeProduct::Facts
    def daily
      rows.group_by { |row| row.at.utc.to_date }.transform_values(&:size)
    end
  end

  # Accepts the country filter and then ignores it.
  class IgnoresFilters < FakeProduct::Facts
    private

    def rows = FakeProduct.facts_for(shop, period_range)
  end

  class SloppyProduct < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: {
          "fake.utc_series" => FakeProduct.definition(operations: [:query], reader: UtcSeries.with),
          "fake.ignores_filters" => FakeProduct.definition(
            operations: [:query], grains: ["total"], reader: IgnoresFilters.with(accepted_filters: ["country"]),
          ),
        },
      )
    end
  end

  Minitest::Runnable.runnables.delete(SloppyProduct)

  def test_a_day_series_cut_in_utc_fails_the_day_boundary_check
    result = SloppyProduct.new("test_reader_contract_counts_each_day_in_the_shops_time_zone").run

    refute(result.passed?)
    assert_match(/fake.utc_series in Asia\/Kuala_Lumpur: the day series cuts days differently/, result.failures.first.message)
  end

  def test_an_ignored_filter_fails_the_filter_check
    result = SloppyProduct.new("test_reader_contract_filters_keep_and_drop_the_seeded_fact").run

    refute(result.passed?)
    assert_match(/fake.ignores_filters: filter country kept a fact it should drop/, result.failures.first.message)
  end

  # Its data_start follows another metric, so this one's earlier facts are left out of all_time.
  class LateDataStart < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: { "fake.requests" => FakeProduct.definition(operations: [:query], reader: FakeProduct::Facts.with, all_time: true) },
        data_start: ->(_shop, time_zone:) { DAY + 1 },
      )
    end
  end

  Minitest::Runnable.runnables.delete(LateDataStart)

  def test_a_data_start_later_than_a_metrics_first_fact_fails_the_all_time_check
    result = LateDataStart.new("test_reader_contract_all_time_reaches_the_metrics_first_fact").run

    refute(result.passed?)
    assert_match(/fake.requests: data_start is later than its first fact/, result.failures.first.message)
  end

  # Files a blank country under a made-up label.
  class LabelsBlanks < FakeProduct::Facts
    def breakdown(dimension:)
      groups, attributes = super
      [groups.transform_keys { |label| label || "Unknown" }, attributes]
    end
  end

  class BlankLabeller < ReaderContractTest
    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: { "fake.orders" => FakeProduct.definition(dimensions: ["country"], reader: LabelsBlanks.with) },
      )
    end
  end

  Minitest::Runnable.runnables.delete(BlankLabeller)

  def test_a_blank_fact_given_a_group_fails_the_blank_check
    result = BlankLabeller.new("test_reader_contract_keeps_a_blank_fact_in_the_headline_only").run

    refute(result.passed?)
    assert_match(/fake.orders: a fact with no country landed in a group/, result.failures.first.message)
  end

  # A reader whose facts add up to 0. Readers below break it one way at a time.
  class Net < FakeProduct::Facts
    private

    def value_of(rows) = PostcoAnalytics::Sum.new(amount: rows.sum(&:amount), rows: rows.size)
  end

  # Says 0 for rows that cancel out, without saying there were any.
  class PlainNet < Net
    private

    def value_of(rows) = rows.sum(&:amount)
  end

  # Claims a row on every day of the range.
  class RowEveryDay < Net
    def daily
      (time_range.start_date..time_range.end_date).index_with { PostcoAnalytics::Sum.new(amount: 0, rows: 1) }.merge(super)
    end
  end

  # Counts rows of every shop.
  class EveryShopsRows < Net
    def total = PostcoAnalytics::Sum.new(amount: super.amount, rows: FakeProduct.facts.count { |fact| period_range.cover?(fact.at) })
  end

  class OpenNet < FakeProduct::OpenFacts
    private

    def value_of(rows) = PostcoAnalytics::Sum.new(amount: rows.sum(&:amount), rows: rows.size)
  end

  # Claims a row even for a shop without any.
  class OpenNetAlwaysRows < OpenNet
    private

    def value_of(rows) = PostcoAnalytics::Sum.new(amount: rows.sum(&:amount), rows: 1)
  end

  # Loses the row count in one grain of its own series.
  class PlainMonths < Net
    def series = grain == "month" ? super.transform_values(&:amount) : super
  end

  class ZeroSeeded < ReaderContractTest
    READER = Net

    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: { "fake.net" => FakeProduct.definition(unit: "minor_currency_units", reader: self.class::READER.with) },
      )
    end

    def reader_contract_seed_zero(_metric, shop, at:)
      [1_000, -1_000].each { |amount| FakeProduct.record(shop: shop, at: at, amount: amount) }
      0
    end
  end

  class ZeroUnreported < ZeroSeeded
    READER = PlainNet
  end

  class ZeroEveryDay < ZeroSeeded
    READER = RowEveryDay
  end

  class ZeroEveryShop < ZeroSeeded
    READER = EveryShopsRows
  end

  class ZeroPlainMonths < ZeroSeeded
    READER = PlainMonths
  end

  class ZeroRightNow < ZeroSeeded
    READER = OpenNet

    def reader_contract_catalog
      @reader_contract_catalog ||= FakeProduct.catalog(
        definitions: {
          "fake.open_net" => FakeProduct.definition(
            unit: "minor_currency_units", grains: ["total"], operations: [:query], reader: self.class::READER.with, point_in_time: true,
          ),
        },
      )
    end
  end

  class ZeroRightNowAlwaysRows < ZeroRightNow
    READER = OpenNetAlwaysRows
  end

  class ZeroPrivateSeed < ZeroSeeded
    private :reader_contract_seed_zero
  end

  # Says 0, but its facts add up to something else.
  class ZeroClaimed < ZeroSeeded
    def reader_contract_seed_zero(_metric, shop, at:)
      FakeProduct.record(shop: shop, at: at, amount: 700)
      0
    end
  end

  class ZeroNeverSeeded < ZeroSeeded
    def reader_contract_seed_zero(*, **) = nil
  end

  class ZeroMisSeeded < ZeroSeeded
    def reader_contract_seed_zero(_metric, shop, at:)
      FakeProduct.record(shop: shop, at: at, amount: 1_000)
      1_000
    end
  end

  [
    ZeroSeeded, ZeroUnreported, ZeroEveryDay, ZeroEveryShop, ZeroPlainMonths, ZeroRightNow, ZeroRightNowAlwaysRows,
    ZeroPrivateSeed, ZeroClaimed, ZeroNeverSeeded, ZeroMisSeeded,
  ].each { |kit| Minitest::Runnable.runnables.delete(kit) }

  def run_zero_check(kit) = kit.new("test_reader_contract_tells_a_real_zero_from_no_rows").run

  def test_a_reader_reporting_its_rows_passes_the_zero_check
    [ZeroSeeded, ZeroRightNow, ZeroPrivateSeed].each do |kit|
      result = run_zero_check(kit)

      assert(result.passed?, "#{kit}: #{result.failures.map(&:message).join}")
    end
  end

  def test_the_zero_check_is_skipped_without_its_seed
    assert(run_zero_check(ReaderContractTest).skipped?)
  end

  {
    ZeroUnreported => /fake.net: the total says no data for rows that add up to 0/,
    ZeroEveryDay => /fake.net: the day series reports rows in a range without any/,
    ZeroEveryShop => /fake.net: the total reports rows in a range without any/,
    ZeroPlainMonths => /fake.net: the month series says no data for rows that add up to 0/,
    ZeroRightNowAlwaysRows => /fake.open_net: the total reports rows in a range without any/,
    ZeroClaimed => /fake.net: the total is not 0 for the facts/,
    ZeroNeverSeeded => /reader_contract_seed_zero seeded no metric/,
    ZeroMisSeeded => /fake.net: reader_contract_seed_zero must give 0/,
  }.each do |kit, message|
    define_method("test_#{kit.name.demodulize.underscore}_fails_the_zero_check") do
      result = run_zero_check(kit)

      refute(result.passed?)
      assert_match(message, result.failures.first.message)
    end
  end

  def test_the_same_reader_still_passes_the_checks_it_does_not_break
    result = BrokenProduct.new("test_reader_contract_refuses_an_unknown_filter").run

    assert(result.passed?)
  end
end
