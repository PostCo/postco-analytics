# frozen_string_literal: true

require "test_helper"

# What a catalog refuses at boot, and the listing and description it answers.
class CatalogTest < Minitest::Test
  include FakeProductTest

  def build(definitions, **overrides)
    FakeProduct.catalog(definitions: definitions, **overrides)
  end

  def test_fetch_refuses_an_unknown_key
    error = assert_raises(PostcoAnalytics::UnknownMetricError) { catalog.fetch("fake.nope") }

    assert_equal("Unknown metric 'fake.nope'. Call list_metrics for the valid metric keys.", error.message)
    assert_equal(:not_found, error.http_status)
  end

  def test_by_class_filters_and_refuses_an_unknown_class
    assert_equal(["fake.customers"], catalog.by_class("identifying").map(&:key))
    assert_equal(catalog.all, catalog.by_class(nil))

    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { catalog.by_class("secret") }
    assert_equal("Unknown class 'secret'. Valid values are aggregate, identifying.", error.message)
  end

  def test_summary_carries_the_catalogs_own_values
    assert_equal(
      {
        key: "fake.orders",
        summary: "Summary.",
        unit: "count",
        class: "aggregate",
        grains: ["total", "day", "week", "month"],
        dimensions: ["country", "status"],
        sensitive_dimensions: ["country"],
        filters: ["country", "status"],
        operations: ["query", "breakdown", "compare"],
        freshness: { basis: "live", max_staleness_seconds: 0, next_refresh_at: nil },
      },
      metric("fake.orders").to_summary(shop: shop),
    )
  end

  def test_description_names_the_currency_only_for_money
    assert_equal("MYR", metric("fake.revenue").to_description(shop: shop)[:currency])
    assert_nil(metric("fake.orders").to_description(shop: shop)[:currency])
    assert_equal("placed_at", metric("fake.orders").to_description(shop: shop)[:time_basis])
    assert_equal("2026-12-14.1", metric("fake.orders").to_description(shop: shop)[:definition_version])
  end

  def test_description_reports_operations_this_api_does_not_serve_separately
    description = metric("fake.customers").to_description(shop: shop)

    assert_equal([], description[:operations])
    assert_equal(["records"], description[:unavailable_operations])
  end

  def test_a_registered_freshness_basis_reports_its_staleness
    assert_equal(
      { basis: "nightly_rollup", max_staleness_seconds: 86_400, next_refresh_at: "2026-06-11T02:00:00Z" },
      metric("fake.nightly_orders").freshness(shop),
    )
  end

  def test_supports_refuses_in_the_callers_words
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) do
      metric("fake.return_rate").supports!(:compare, "cannot be compared across periods.")
    end

    assert_equal("Metric 'fake.return_rate' cannot be compared across periods.", error.message)
  end

  def test_supports_names_an_operation_defined_but_not_served
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) do
      metric("fake.customers").supports!(:query, "cannot be queried over time.")
    end

    assert_equal(
      "Metric 'fake.customers' is defined for records, which this API does not serve yet. " \
        "No operation currently returns it.",
      error.message,
    )
  end

  def test_refuses_a_filter_its_reader_cannot_apply
    error = assert_raises(ArgumentError) { FakeProduct::Facts.with(accepted_filters: ["colour"]) }

    assert_match(/unknown accepted_filters \["colour"\] — known values are country, status/, error.message)
  end

  def test_refuses_an_option_a_reader_family_does_not_know
    assert_raises(ArgumentError) { FakeProduct::Facts.with(aggregate: :median) }
  end

  def test_refuses_a_dimension_its_reader_cannot_break_down_by
    definition = FakeProduct.definition(dimensions: ["colour"], reader: FakeProduct::Facts.with)

    error = assert_raises(ArgumentError) { build({ "x.y" => definition }) }
    assert_equal("x.y: its reader cannot break down by colour", error.message)
  end

  def test_refuses_an_aggregate_metric_without_a_reader
    error = assert_raises(ArgumentError) { build({ "x.y" => FakeProduct.definition }) }

    assert_equal("x.y: query, breakdown, compare need a reader", error.message)
  end

  def test_refuses_an_unknown_unit
    definition = FakeProduct.definition(unit: "percent", reader: FakeProduct::Facts.with)

    assert_raises(ArgumentError) { build({ "x.y" => definition }) }
  end

  def test_refuses_a_ratio_offered_for_comparison
    definition = FakeProduct.definition(unit: "ratio", reader: FakeProduct::ReturnRate.with)

    error = assert_raises(ArgumentError) { build({ "x.y" => definition }) }
    assert_equal("x.y: a ratio cannot be compared across periods; drop :compare", error.message)
  end

  def test_refuses_a_ratio_declared_additive
    definition = FakeProduct.definition(unit: "ratio", operations: [:query], additive: true, reader: FakeProduct::ReturnRate.with)

    assert_raises(ArgumentError) { build({ "x.y" => definition }) }
  end

  def test_refuses_an_unknown_data_class
    definition = FakeProduct.definition(data_class: "secret", reader: FakeProduct::Facts.with)

    assert_raises(ArgumentError) { build({ "x.y" => definition }) }
  end

  def test_refuses_an_unregistered_freshness_basis
    error = assert_raises(ArgumentError) { build(FakeProduct::DEFINITIONS, freshness: {}) }

    assert_match(/freshness basis "nightly_rollup" is not registered/, error.message)
  end

  def test_refuses_a_money_metric_without_a_currency
    error = assert_raises(ArgumentError) { build(FakeProduct::DEFINITIONS, currency: nil, currency_eras: nil) }

    assert_match(/fake.revenue: a money metric needs/, error.message)
  end

  def test_defaults_currency_eras_to_the_shops_one_currency
    catalog = build(FakeProduct::DEFINITIONS, currency_eras: nil)
    eras = catalog.currency_eras(FakeProduct::Shop.new(currency: "MYR"), time_zone: "UTC", period: nil)

    assert_equal("MYR", eras.single_currency)
    refute(eras.mixed?)
  end

  def test_refuses_operations_written_as_strings
    error = assert_raises(ArgumentError) { build({ "x.y" => FakeProduct.definition(operations: ["query"], reader: FakeProduct::Facts.with) }) }

    assert_match(/x.y: unknown operations \["query"\]/, error.message)
  end

  def test_refuses_an_unknown_grain
    error = assert_raises(ArgumentError) { build({ "x.y" => FakeProduct.definition(grains: ["total", "days"], reader: FakeProduct::Facts.with) }) }

    assert_match(/x.y: unknown grains \["days"\]/, error.message)
  end

  def test_refuses_a_key_the_routes_cannot_serve
    error = assert_raises(ArgumentError) { build({ "x.AOV-lift" => FakeProduct.definition(reader: FakeProduct::Facts.with) }) }

    assert_match(/a metric key uses only lowercase letters/, error.message)
  end

  def test_names_the_metric_missing_an_attribute
    error = assert_raises(ArgumentError) { build({ "x.y" => FakeProduct.definition(reader: FakeProduct::Facts.with).except(:includes) }) }

    assert_match(/\Ax.y: missing keyword: :includes/, error.message)
  end

  def test_tells_a_catalog_with_filters_to_pass_a_vocabulary
    error = assert_raises(ArgumentError) { build(FakeProduct::DEFINITIONS, filter_vocabulary: nil) }

    assert_match(/pass the catalog a filter_vocabulary:/, error.message)
  end

  def test_refuses_a_filter_kind_the_vocabulary_does_not_know
    vocabulary = Class.new(FakeProduct::Vocabulary) { const_set(:KINDS, [:countries]) }

    error = assert_raises(ArgumentError) { build(FakeProduct::DEFINITIONS, filter_vocabulary: vocabulary) }
    assert_match(/filter status takes :statuses/, error.message)
  end

  def test_refuses_a_data_start_without_a_name
    assert_raises(ArgumentError) { build(FakeProduct::DEFINITIONS, data_start_name: nil) }
  end

  def test_refuses_a_shop_with_no_time_zone
    assert_raises(ArgumentError) { catalog.time_zone_for(FakeProduct::Shop.new(time_zone: "")) }
  end

  def test_refuses_an_average_declared_additive
    error = assert_raises(ArgumentError) do
      build({ "fake.rating" => FakeProduct.definition(unit: "average", additive: true, reader: FakeProduct::Facts.with(aggregate: :average)) })
    end

    assert_equal("fake.rating: an average is not additive", error.message)
  end

  def test_a_freshness_hook_answers_for_the_shop
    synced = { 1 => 60, 2 => 7_200 }
    nightly = build(
      { "fake.nightly" => FakeProduct.definition(reader: FakeProduct::Nightly.with) },
      freshness: { "nightly_rollup" => ->(shop) { { max_staleness_seconds: synced.fetch(shop.id), next_refresh_at: nil } } },
    ).fetch("fake.nightly")

    synced.each do |id, seconds|
      other = FakeProduct::Shop.new(id: id, time_zone: ZONE, currency: "MYR")

      assert_equal({ basis: "nightly_rollup", max_staleness_seconds: seconds, next_refresh_at: nil }, nightly.to_summary(shop: other)[:freshness])
    end
  end

  class SyncFreshness
    def call(_shop) = { max_staleness_seconds: 5, next_refresh_at: nil }
  end

  def test_refuses_a_freshness_hook_that_does_not_take_the_shop
    definitions = { "fake.nightly" => FakeProduct.definition(reader: FakeProduct::Nightly.with) }

    [-> { {} }, ->(_shop, _zone) { {} }, ->(_shop, zone:) { zone }].each do |hook|
      error = assert_raises(ArgumentError) { build(definitions, freshness: { "nightly_rollup" => hook }) }

      assert_equal('freshness "nightly_rollup" must take the shop: ->(shop) { ... }', error.message)
    end
    [->(_shop) { {} }, SyncFreshness.new, SyncFreshness.new.method(:call)].each do |hook|
      assert(build(definitions, freshness: { "nightly_rollup" => hook }))
    end
  end

  def test_a_metric_may_name_its_own_time_basis
    own = build({
      "fake.saves" => FakeProduct.definition(reader: FakeProduct::Facts.with, time_basis: "offered_at"),
      "fake.edits" => FakeProduct.definition(reader: FakeProduct::Facts.with),
    })

    assert_equal("offered_at", own.fetch("fake.saves").to_description(shop: shop)[:time_basis])
    assert_equal("placed_at", own.fetch("fake.edits").to_description(shop: shop)[:time_basis])
  end

  def test_refuses_a_time_basis_that_is_not_text
    error = assert_raises(ArgumentError) do
      build({ "fake.saves" => FakeProduct.definition(reader: FakeProduct::Facts.with, time_basis: ->(_shop) { "offered_at" }) })
    end

    assert_match(/\Afake.saves: time_basis is the name of a timestamp, as text/, error.message)
  end

  def test_every_operation_reports_the_metrics_own_time_basis
    saves = build({
      "fake.saves" => FakeProduct.definition(reader: FakeProduct::Facts.with, time_basis: "offered_at", dimensions: ["country"]),
    }).fetch("fake.saves")
    shared = { shop: shop, metric: saves, correlation_id: "req-1" }

    [
      PostcoAnalytics::QueryService.new(**shared, time_range: june),
      PostcoAnalytics::BreakdownService.new(**shared, time_range: june, dimension: "country"),
      PostcoAnalytics::ComparisonService.new(**shared, period_a: range("2026-05-01", "2026-05-31"), period_b: june),
    ].each { |service| assert_equal("offered_at", service.call[:meta][:time_basis]) }
  end

  def test_refuses_a_right_now_figure_that_offers_a_period
    reader = FakeProduct::OpenFacts.with
    valid = { reader: reader, point_in_time: true, grains: ["total"], operations: [:query, :breakdown] }

    assert(build({ "fake.open" => FakeProduct.definition(**valid) }))
    [{ grains: ["total", "day"] }, { operations: [:query, :compare] }, { additive: true }, { all_time: true }].each do |wrong|
      error = assert_raises(ArgumentError) { build({ "fake.open" => FakeProduct.definition(**valid, **wrong) }) }

      assert_equal(
        "fake.open: a point_in_time metric takes grains [\"total\"] and no :compare, additive or all_time", error.message,
      )
    end
  end

  def test_refuses_all_time_without_a_data_start
    error = assert_raises(ArgumentError) do
      build({ "fake.rating" => FakeProduct.definition(reader: FakeProduct::Facts.with, all_time: true) }, data_start: nil)
    end

    assert_equal("fake.rating: all_time needs the catalog's data_start", error.message)
  end

  def test_refuses_flags_that_are_not_true_or_false
    [:point_in_time, :all_time].each do |flag|
      error = assert_raises(ArgumentError) do
        build({ "fake.open" => FakeProduct.definition(reader: FakeProduct::Facts.with, flag => "yes") })
      end

      assert_equal("fake.open: #{flag} must be true or false, got \"yes\"", error.message)
    end
  end

  def test_names_the_basis_of_a_freshness_hook_that_cannot_be_called
    error = assert_raises(ArgumentError) { build({}, freshness: { "nightly_rollup" => { max_staleness_seconds: 5 } }) }

    assert_equal('freshness "nightly_rollup" must take the shop: ->(shop) { ... }', error.message)
  end
end
