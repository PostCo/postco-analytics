# frozen_string_literal: true

require "test_helper"

class MetricQueryTest < Minitest::Test
  include FakeProductTest

  def query(key, time_range: june, **options)
    PostcoAnalytics::MetricQuery.new(shop: shop, metric: metric(key), time_range: time_range, **options)
  end

  def test_counts_only_the_facts_inside_the_range
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"))
    FakeProduct.record(shop: shop, at: at("2026-07-10 10:00"))

    assert_equal(1, query("fake.orders").total)
  end

  def test_applies_filters_through_the_reader
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: "MY")
    FakeProduct.record(shop: shop, at: at("2026-06-11 10:00"), country: "SG")

    assert_equal(1, query("fake.orders", filters: { "country" => ["SG"] }).total)
  end

  def test_ranks_groups_largest_first_then_by_label_and_drops_blank_ones
    [["SG", 2], ["MY", 2], ["TH", 5], [nil, 9]].each do |country, count|
      count.times { FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), country: country) }
    end

    result = query("fake.orders").breakdown(dimension: "country", limit: 2)

    assert_equal([{ group: "TH", amount: 5 }, { group: "MY", amount: 2 }], result[:groups])
    assert_equal(3, result[:total_groups])
  end

  def test_turns_a_cancelled_query_into_a_timeout
    catalog = FakeProduct.catalog(statement_timeout: ->(_seconds, &_block) { raise PostcoAnalytics::QueryCanceled })
    query = PostcoAnalytics::MetricQuery.new(shop: shop, metric: catalog.fetch("fake.orders"), time_range: june)

    error = assert_raises(PostcoAnalytics::TimeoutError) { query.total }
    assert_equal("Query exceeded the 10 second limit. Narrow the range or use a coarser grain.", error.message)
    assert_equal(:gateway_timeout, error.http_status)
  end

  def test_runs_every_read_inside_the_statement_timeout
    seconds = []
    catalog = FakeProduct.catalog(statement_timeout: ->(limit, &block) { seconds << limit; block.call })

    PostcoAnalytics::MetricQuery.new(shop: shop, metric: catalog.fetch("fake.orders"), time_range: june).total

    assert_equal([10], seconds)
  end

  def test_names_the_one_currency_of_a_money_range
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), currency: "SGD")

    assert_equal("SGD", query("fake.revenue").money_currency)
    assert_nil(query("fake.orders").money_currency)
  end

  def test_refuses_a_money_range_spanning_a_currency_change
    FakeProduct.record(shop: shop, at: at("2026-06-10 10:00"), currency: "SGD")
    FakeProduct.record(shop: shop, at: at("2026-06-20 10:00"), currency: "MYR")

    error = assert_raises(PostcoAnalytics::MixedCurrencyRangeError) { query("fake.revenue").money_currency }
    assert_equal(
      "This range spans a change of shop currency (MYR and SGD), so the amounts in it are not all in one " \
        "currency and cannot be added together. Query the periods either side of the change separately, or " \
        "call breakdown_metric with dimension shop_currency for one figure per currency over the range as asked.",
      error.message,
    )
  end
end
