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

  def reader_contract_seed(_metric, shop, at:)
    FakeProduct.record(shop: shop, at: at, amount: 1_500, returned: true)
  end

  def reader_contract_filter_value(_metric, key)
    { "country" => "MY", "status" => "completed" }.fetch(key)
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

  def test_the_same_reader_still_passes_the_checks_it_does_not_break
    result = BrokenProduct.new("test_reader_contract_refuses_an_unknown_filter").run

    assert(result.passed?)
  end
end
