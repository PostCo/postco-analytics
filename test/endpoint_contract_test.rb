# frozen_string_literal: true

require "test_helper"
require "action_controller"
require "action_dispatch/testing/integration"
require "postco_analytics/controller"

class ContractFiguresController < ActionController::API
  include PostcoAnalytics::Controller

  SHOP = FakeProduct::Shop.new(id: 1, time_zone: "Asia/Kuala_Lumpur", currency: "MYR")

  private

  def analytics_catalog = FakeProduct::CATALOG
  def analytics_shop = SHOP
  def correlation_id = "req-1"
  def authorize_analytics_metric!(_metric) = nil
  def analytics_metric_listed?(_metric) = true
end

class EndpointContractTest < ActionDispatch::IntegrationTest
  include PostcoAnalytics::EndpointContract

  ROUTES = ActionDispatch::Routing::RouteSet.new.tap do |routes|
    routes.draw { scope("analytics") { PostcoAnalytics::Routes.draw(self, controller: "contract_figures") } }
  end

  def app = ROUTES
  def setup = FakeProduct.reset!

  def analytics_contract_catalog = FakeProduct::CATALOG
  def analytics_contract_path = "/analytics"
  def analytics_contract_headers = {}
end

# The catalog allows a breakdown metric with no dimensions; the kit still tests every argument.
class EndpointContractWithoutDimensionsTest < EndpointContractTest
  CATALOG = FakeProduct.catalog(definitions: { "fake.orders" => FakeProduct.definition(reader: FakeProduct::Facts.with) })

  def analytics_contract_catalog = CATALOG
end
