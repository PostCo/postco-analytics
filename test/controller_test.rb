# frozen_string_literal: true

require "test_helper"
require "json"
require "rack/mock"
require "postco_analytics/controller"

class AnalyticsController < ActionController::API
  include PostcoAnalytics::Controller

  HIDDEN = ["fake.nightly_orders"].freeze

  private

  def analytics_catalog = FakeProduct::CATALOG
  def analytics_shop = ControllerTest::SHOP
  def correlation_id = "req-1"

  def authorize_analytics_metric!(metric)
    return unless HIDDEN.include?(metric.key)

    raise PostcoAnalytics::InsufficientScopeError, "Not for you."
  end

  def analytics_metric_listed?(metric) = !HIDDEN.include?(metric.key)
end

class ControllerTest < Minitest::Test
  include FakeProductTest

  SHOP = FakeProduct::Shop.new(id: 1, time_zone: "Asia/Kuala_Lumpur", currency: "MYR")

  ROUTES = ActionDispatch::Routing::RouteSet.new.tap do |routes|
    routes.draw do
      scope "v1", defaults: { format: :json } do
        PostcoAnalytics::Routes.draw(self, controller: "analytics")
      end
    end
  end

  def shop(**) = SHOP

  def request(method, path, params = nil)
    options = { "CONTENT_TYPE" => "application/json" }
    options[:input] = params.to_json if params
    response = Rack::MockRequest.new(ROUTES).request(method, path, options)
    [response.status, JSON.parse(response.body, symbolize_names: true)]
  end

  def june = { start_date: "2026-06-01", end_date: "2026-06-30" }

  def test_lists_the_metrics_this_caller_may_read
    status, body = request("GET", "/v1/metrics")

    assert_equal(200, status)
    refute_includes(body[:data][:metrics].map { |metric| metric[:key] }, "fake.nightly_orders")
    assert_equal("2026-12-14.1", body[:meta][:definition_version])
    assert_equal(body[:data][:metrics].size, body[:meta][:row_count])
    assert_equal("req-1", body[:meta][:correlation_id])
  end

  def test_lists_by_class
    _, body = request("GET", "/v1/metrics?class=identifying")

    assert_equal(["fake.customers"], body[:data][:metrics].map { |metric| metric[:key] })
  end

  def test_refuses_an_unknown_argument_to_the_listing
    status, body = request("GET", "/v1/metrics?sort=name")

    assert_equal(400, status)
    assert_equal(
      { code: "invalid_argument", message: "Unknown argument sort. This operation accepts class.", correlation_id: "req-1" },
      body[:error],
    )
  end

  def test_describes_a_metric_whose_key_carries_a_dot
    status, body = request("GET", "/v1/metrics/fake.revenue")

    assert_equal(200, status)
    assert_equal("fake.revenue", body[:data][:key])
    assert_equal("MYR", body[:data][:currency])
  end

  def test_describe_answers_unknown_metric_for_an_invented_key
    status, body = request("GET", "/v1/metrics/fake.nope")

    assert_equal(404, status)
    assert_equal("unknown_metric", body[:error][:code])
  end

  def test_describe_asks_the_product_to_authorize
    status, body = request("GET", "/v1/metrics/fake.nightly_orders")

    assert_equal(403, status)
    assert_equal("insufficient_scope", body[:error][:code])
  end

  def test_queries_a_metric
    FakeProduct.record(shop: SHOP, at: Time.utc(2026, 6, 10))
    status, body = request("POST", "/v1/query", { metric: "fake.orders", **june })

    assert_equal(200, status)
    assert_equal({ value: 1, formatted: "1", currency: nil, exponent: nil }, body[:data][:total])
  end

  def test_applies_filters_sent_as_an_object
    FakeProduct.record(shop: SHOP, at: Time.utc(2026, 6, 10), country: "SG")
    _, body = request("POST", "/v1/query", { metric: "fake.orders", filters: { country: "SG" }, **june })

    assert_equal(1, body[:data][:total][:value])
  end

  def test_refuses_filters_that_are_not_an_object
    status, body = request("POST", "/v1/query", { metric: "fake.orders", filters: ["SG"], **june })

    assert_equal(400, status)
    assert_equal("filters must be an object of filter keys to lists of values.", body[:error][:message])
  end

  def test_refuses_an_unknown_argument_rather_than_ignoring_it
    _, body = request("POST", "/v1/query", { metric: "fake.orders", shop_id: 2, colour: "red", **june })

    assert_equal(
      "Unknown arguments colour, shop_id. This operation accepts end_date, filters, grain, metric, relative_range, start_date.",
      body[:error][:message],
    )
  end

  def test_names_the_argument_the_type_it_should_be_and_the_type_sent
    valid = { metric: "fake.orders", dimension: "country", **june }

    {
      ["query", { **june, metric: 7 }] => "metric must be a string, got a number.",
      ["query", { **valid.except(:dimension), grain: ["day"] }] => "grain must be a string, got a list.",
      ["query", { metric: "fake.orders", relative_range: { x: 1 } }] => "relative_range must be a string, got an object.",
      ["breakdown", { **valid, limit: [5] }] => "limit must be a whole number, got a list.",
      ["breakdown", { **valid, limit: true }] => "limit must be a whole number, got a boolean.",
      ["query", { metric: "fake.orders", **june, filters: { country: [["MY"]] } }] => "filters.country must be a list of strings.",
      ["compare", { metric: "fake.orders", period_a: "last_7_days", period_b: june }] =>
        "period_a must be an object with a relative_range, or a start_date and end_date, got a string.",
      ["compare", { metric: "fake.orders", period_a: june, period_b: { relative_range: 7 } }] =>
        "period_b.relative_range must be a string, got a number.",
    }.each do |(operation, params), message|
      status, body = request("POST", "/v1/#{operation}", params)

      assert_equal([400, "invalid_argument", message], [status, *body[:error].values_at(:code, :message)])
    end
  end

  def test_still_answers_the_loose_arguments_it_always_took
    valid = { metric: "fake.orders", **june }

    [
      ["breakdown", { **valid, dimension: "country", limit: "5" }],
      ["breakdown", { **valid, dimension: "country", limit: 5.0 }],
      ["breakdown", { **valid, dimension: "country", limit: "" }],
      ["query", { **valid, filters: [] }],
      ["query", { **valid, grain: nil, filters: nil, relative_range: "" }],
      ["query", { **valid, filters: { country: "MY" } }],
      ["compare", { metric: "fake.orders", period_a: { start_date: "2026-05-01", end_date: "2026-05-31" }, period_b: june, limit: nil, dimension: nil }],
      ["compare", { metric: "fake.orders", period_a: { start_date: "2026-05-01", end_date: "2026-05-31" }, period_b: june, limit: [5] }],
    ].each { |operation, params| assert_equal(200, request("POST", "/v1/#{operation}", params).first, params.inspect) }
  end

  def test_refuses_a_class_of_the_wrong_type
    status, body = request("GET", "/v1/metrics?class[]=aggregate")

    assert_equal([400, "class must be a string, got a list."], [status, body[:error][:message]])
  end

  def test_requires_a_metric
    status, body = request("POST", "/v1/query", june)

    assert_equal(400, status)
    assert_equal("Missing required parameter 'metric'.", body[:error][:message])
  end

  def test_breaks_a_metric_down
    FakeProduct.record(shop: SHOP, at: Time.utc(2026, 6, 10), country: "SG")
    status, body = request("POST", "/v1/breakdown", { metric: "fake.orders", dimension: "country", limit: 5, **june })

    assert_equal(200, status)
    assert_equal("SG", body[:data][:groups].first[:group])
  end

  def test_requires_a_dimension
    _, body = request("POST", "/v1/breakdown", { metric: "fake.orders", **june })

    assert_equal("Missing required parameter 'dimension'.", body[:error][:message])
  end

  def test_compares_two_periods
    status, body = request(
      "POST", "/v1/compare",
      { metric: "fake.orders", period_a: { start_date: "2026-05-01", end_date: "2026-05-31" }, period_b: june },
    )

    assert_equal(200, status)
    assert_equal({ start: "2026-06-01", end: "2026-06-30" }, body[:data][:period_b][:range])
  end

  def test_requires_both_periods
    _, body = request("POST", "/v1/compare", { metric: "fake.orders", period_b: june })

    assert_equal(
      "period_a is required. Give each period either a relative_range, or a start_date and end_date as YYYY-MM-DD.",
      body[:error][:message],
    )
  end

  def test_refuses_an_unknown_key_inside_a_period
    _, body = request("POST", "/v1/compare", { metric: "fake.orders", period_a: { **june, grain: "day" }, period_b: june })

    assert_equal("Unknown key grain in period_a. A period accepts relative_range, start_date, end_date.", body[:error][:message])
  end

  def test_enforces_the_range_cap_on_each_side
    status, body = request(
      "POST", "/v1/compare",
      { metric: "fake.orders", period_a: { start_date: "2024-01-01", end_date: "2025-06-30" }, period_b: june },
    )

    assert_equal(400, status)
    assert_equal("range_too_large", body[:error][:code])
  end

  def test_a_reader_can_say_the_shops_data_is_not_ready
    message = "Sales need the store's orders connected."
    FakeProduct.not_ready = message
    status, body = request("POST", "/v1/query", { metric: "fake.orders", **june })

    assert_equal(409, status)
    assert_equal({ code: "data_not_ready", message: message, correlation_id: "req-1" }, body[:error])
  end

  def test_answers_all_time_from_the_shops_first_data
    FakeProduct.record(shop: SHOP, at: Time.utc(2020, 1, 10))
    FakeProduct.record(shop: SHOP, at: Time.utc(2026, 6, 10))
    travel_to(Time.utc(2026, 8, 1)) do
      status, body = request("POST", "/v1/query", { metric: "fake.rating", relative_range: "all_time", grain: "month" })

      assert_equal(200, status)
      assert_equal({ start: "2020-01-10", end: "2026-08-01" }, body[:meta][:effective_range])
      assert_equal(80, body[:data][:series].size)
      status, body = request("POST", "/v1/breakdown", { metric: "fake.rating", relative_range: "all_time", dimension: "country" })

      assert_equal([200, "1.0"], [status, body[:data][:groups].first[:formatted]])
    end
  end

  def test_all_time_for_a_shop_without_data_is_empty
    status, body = request("POST", "/v1/query", { metric: "fake.rating", relative_range: "all_time" })

    assert_equal([200, "range_before_onboarding"], [status, body[:meta][:empty_reason]])
  end

  def test_all_time_keeps_the_series_cap
    FakeProduct.record(shop: SHOP, at: Time.utc(2020, 1, 10))
    status, body = request("POST", "/v1/query", { metric: "fake.rating", relative_range: "all_time", grain: "day" })

    assert_equal([400, "range_too_large"], [status, body[:error][:code]])
  end

  def test_refuses_all_time_where_it_is_not_offered
    _, body = request("POST", "/v1/query", { metric: "fake.orders", relative_range: "all_time" })

    assert_equal("Metric 'fake.orders' doesn't offer all_time. Pass start_date and end_date as YYYY-MM-DD.", body[:error][:message])
  end

  def test_refuses_all_time_in_a_comparison
    status, body = request("POST", "/v1/compare", { metric: "fake.rating", period_a: { relative_range: "all_time" }, period_b: june })

    assert_equal(400, status)
    assert_equal("period_a can't be all_time: a comparison needs two periods. Pass start_date and end_date as YYYY-MM-DD.", body[:error][:message])
  end

  def test_answers_a_figure_for_right_now
    FakeProduct.record(shop: SHOP, at: Time.utc(2026, 1, 10))
    travel_to(Time.utc(2026, 6, 10, 20)) do # already the 11th in the shop's zone
      [{ relative_range: "today" }, { start_date: "2026-06-11", end_date: "2026-06-11" }].each do |range|
        [["query", {}], ["breakdown", { dimension: "country" }]].each do |operation, own|
          status, body = request("POST", "/v1/#{operation}", { metric: "fake.open_orders", **own, **range })

          assert_equal(200, status)
          assert_equal({ start: "2026-06-11", end: "2026-06-11" }, body[:meta][:effective_range])
          assert_equal(1, (body[:data][:total] || body[:data][:groups].first)[:value])
        end
      end
    end
  end

  def test_refuses_any_other_day_for_a_figure_for_right_now
    travel_to(Time.utc(2026, 6, 10, 20)) do
      [{ relative_range: "last_7_days" }, { start_date: "2026-06-10", end_date: "2026-06-10" }].each do |range|
        [["query", {}], ["breakdown", { dimension: "country" }]].each do |operation, own|
          status, body = request("POST", "/v1/#{operation}", { metric: "fake.open_orders", **own, **range })

          assert_equal(400, status)
          assert_equal(
            "Metric 'fake.open_orders' is a figure for right now. Pass start_date and end_date as today's date, 2026-06-11.",
            body[:error][:message],
          )
        end
      end
    end
  end

  # Present only where true, so every other metric's description is as it was.
  def test_describes_and_lists_what_a_metric_offers_beyond_a_period
    described = ["fake.open_orders", "fake.rating", "fake.orders"].map { |key| request("GET", "/v1/metrics/#{key}").last[:data] }
    listed = request("GET", "/v1/metrics").last[:data][:metrics].to_h { |metric| [metric[:key], metric] }

    [described, described.map { |metric| listed.fetch(metric[:key]) }].each do |open_orders, rating, orders|
      assert_equal({ point_in_time: true }, open_orders.slice(:point_in_time, :all_time))
      assert_equal({ all_time: true }, rating.slice(:point_in_time, :all_time))
      assert_empty(orders.slice(:point_in_time, :all_time))
    end
  end

  def test_refuses_a_response_over_the_size_cap
    padding = "x" * (PostcoAnalytics::Limits::MAX_RESPONSE_BYTES + 1)
    controller = AnalyticsController.new

    error = assert_raises(PostcoAnalytics::ResponseTooLargeError) { controller.send(:render_analytics, { data: padding }) }
    assert_match(/\AResponse is 256 KB. Maximum is 256 KB. Narrow the range/, error.message)
    assert_equal(:payload_too_large, error.http_status)
  end
end
