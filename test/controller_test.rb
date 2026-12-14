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

    raise PostcoAnalytics::Error.new("Not for you.", error_code: "insufficient_scope", http_status: :forbidden)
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

  def test_refuses_a_response_over_the_size_cap
    padding = "x" * (PostcoAnalytics::Limits::MAX_RESPONSE_BYTES + 1)
    controller = AnalyticsController.new

    error = assert_raises(PostcoAnalytics::ResponseTooLargeError) { controller.send(:render_analytics, { data: padding }) }
    assert_match(/\AResponse is 256 KB. Maximum is 256 KB. Narrow the range/, error.message)
    assert_equal(:payload_too_large, error.http_status)
  end
end
