# frozen_string_literal: true

require "test_helper"
require "json"
require "rack/mock"
require "postco_mcp_resource/controller"
require "postco_analytics/controller"

# An app serves the figures under postco_mcp_resource, whose audit reads the refusal from @mcp_error.
module McpAudit
  SHOP = FakeProduct::Shop.new(id: 1, time_zone: "Asia/Kuala_Lumpur", currency: "MYR")
  EVENTS = []

  module Hooks
    def self.included(base) = base.mcp_product("Fake")

    private

    def authenticate_mcp_call = nil
    def mcp_audit(event) = EVENTS << event
    def report_mcp_error(*) = nil
    def analytics_catalog = FakeProduct::CATALOG
    def analytics_shop = SHOP
    def correlation_id = request.request_id
    def authorize_analytics_metric!(_metric) = nil
    def analytics_metric_listed?(_metric) = true
  end

  class FiguresController < ActionController::API
    include PostcoMcpResource::Controller
    include PostcoAnalytics::Controller
    include Hooks
  end

  class WrongOrderController < ActionController::API
    include PostcoAnalytics::Controller
    include PostcoMcpResource::Controller
    include Hooks
  end

  class PlainController < ActionController::API
    include PostcoAnalytics::Controller

    class << self
      attr_accessor :last
    end

    private

    def analytics_catalog = FakeProduct::CATALOG.tap { self.class.last = self }
    def analytics_shop = SHOP
    def correlation_id = "req-1"
    def authorize_analytics_metric!(_metric) = nil
  end
end

class McpAuditTest < Minitest::Test
  include FakeProductTest

  ROUTES = ActionDispatch::Routing::RouteSet.new.tap do |routes|
    routes.draw do
      ["figures", "wrong_order", "plain"].each do |name|
        scope(name) { PostcoAnalytics::Routes.draw(self, controller: "mcp_audit/#{name}") }
      end
    end
  end

  JUNE = { start_date: "2026-06-01", end_date: "2026-06-30" }.freeze

  def setup = McpAudit::EVENTS.clear

  def post(path, params)
    response = Rack::MockRequest.new(ROUTES).request(
      "POST", path, { "CONTENT_TYPE" => "application/json", :input => params.to_json },
    )
    [response.status, JSON.parse(response.body, symbolize_names: true)]
  end

  def outcomes = McpAudit::EVENTS.map { |event| event[:outcome] }

  def test_a_refusal_is_audited_once_with_its_own_code
    {
      { metric: "fake.nope", **JUNE } => [404, "unknown_metric"],
      { metric: "fake.orders", **JUNE, grain: "hour" } => [400, "invalid_argument"],
      { metric: "fake.nightly_orders", **JUNE, grain: "day" } => [400, "grain_not_supported"],
      { metric: "fake.orders", **JUNE, filters: { colour: "red" } } => [400, "filter_not_allowed"],
      { metric: "fake.orders", start_date: "2020-01-01", end_date: "2026-06-30" } => [400, "range_too_large"],
      JUNE => [400, "invalid_argument"],
    }.each do |params, (status, code)|
      McpAudit::EVENTS.clear
      actual, body = post("/figures/query", params)

      assert_equal([status, code, [code]], [actual, body[:error][:code], outcomes])
    end
  end

  def test_a_not_ready_shop_is_audited_as_such
    FakeProduct.not_ready = "Connect the store's orders."

    assert_equal(409, post("/figures/query", { metric: "fake.orders", **JUNE }).first)
    assert_equal(["data_not_ready"], outcomes)
  end

  def test_an_answer_is_still_audited_as_a_success
    assert_equal(200, post("/figures/query", { metric: "fake.orders", **JUNE }).first)
    assert_equal(["success"], outcomes)
  end

  # postco_mcp_resource catches StandardError, so included last it would answer for the gem's errors.
  def test_included_in_the_wrong_order_a_refusal_is_an_internal_error
    status, = post("/wrong_order/query", { metric: "fake.nope", **JUNE })

    assert_equal([500, ["internal_error"]], [status, outcomes])
  end

  def test_a_controller_without_the_token_gem_is_left_alone
    status, body = post("/plain/query", { metric: "fake.nope", **JUNE })

    assert_equal([404, "unknown_metric"], [status, body[:error][:code]])
    refute(McpAudit::PlainController.last.instance_variable_defined?(:@mcp_error))
  end
end
