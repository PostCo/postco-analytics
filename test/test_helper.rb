# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "minitest/autorun"
require "active_support/testing/time_helpers"
require "postco_analytics"
require_relative "support/fake_product"

Money.locale_backend = :currency
Money.rounding_mode = BigDecimal::ROUND_HALF_EVEN
Money.default_currency = "USD"
Money.default_formatting_rules = { sign_before_symbol: true }

module FakeProductTest
  include ActiveSupport::Testing::TimeHelpers

  ZONE = "Asia/Kuala_Lumpur"

  def before_setup
    super
    FakeProduct.reset!
  end

  def catalog = FakeProduct::CATALOG
  def metric(key) = catalog.fetch(key)

  def shop(time_zone: ZONE, currency: "MYR")
    @shop ||= FakeProduct::Shop.new(id: 1, time_zone: time_zone, currency: currency)
  end

  def at(local)
    ActiveSupport::TimeZone[shop.time_zone].parse(local)
  end

  def range(first, last, zone: shop.time_zone)
    PostcoAnalytics::TimeRange.resolve(time_zone: zone, start_date: first, end_date: last)
  end

  def june = range("2026-06-01", "2026-06-30")
end
