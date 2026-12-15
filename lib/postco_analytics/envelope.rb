# frozen_string_literal: true

module PostcoAnalytics
  # The response envelope shared by every analytics operation. `empty_reason` and
  # `excluded_fields` are present-and-null rather than absent.
  class Envelope
    EMPTY_REASONS = ["no_data", "all_groups_suppressed", "range_before_onboarding", "metric_unavailable"].freeze

    def initialize(
      shop:,
      metric:,
      time_range:,
      time_basis:,
      correlation_id:,
      grain: nil,
      row_count: 0,
      truncated: false,
      suppressed_groups: 0,
      excluded_fields: [],
      empty_reason: nil,
      effective_range: nil,
      currency: nil,
      mixed_currency: false
    )
      @shop = shop
      @metric = metric
      @time_range = time_range
      @time_basis = time_basis
      @correlation_id = correlation_id
      @grain = grain
      @row_count = row_count
      @truncated = truncated
      @suppressed_groups = suppressed_groups
      @excluded_fields = excluded_fields
      @empty_reason = empty_reason
      @effective_range = effective_range
      @currency = currency
      @mixed_currency = mixed_currency
    end

    def to_h
      {
        metric_key: @metric.key,
        definition_version: @metric.catalog.definition_version,
        time_basis: @time_basis,
        time_zone: @time_range.time_zone,
        currency: currency,
        unit: @metric.unit,
        effective_range: @effective_range || @time_range.to_h,
        grain: @grain,
        as_of: Time.current.utc.iso8601,
        freshness: @metric.freshness(@shop),
        row_count: @row_count,
        truncated: @truncated,
        suppressed_groups: @suppressed_groups,
        excluded_fields: @excluded_fields,
        empty_reason: @empty_reason,
        correlation_id: @correlation_id,
      }
    end

    private

    # A shop_currency breakdown mixes currencies, so there the code travels on each amount instead.
    def currency
      return if @mixed_currency

      @metric.money? ? (@currency.presence || @metric.catalog.currency_for(@shop)) : nil
    end
  end
end
