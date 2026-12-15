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

  def test_the_same_reader_still_passes_the_checks_it_does_not_break
    result = BrokenProduct.new("test_reader_contract_refuses_an_unknown_filter").run

    assert(result.passed?)
  end
end
