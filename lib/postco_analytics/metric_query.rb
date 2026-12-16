# frozen_string_literal: true

module PostcoAnalytics
  # Runs one metric over one time range, as a total, a series, or a breakdown: the statement
  # timeout, the ranking a breakdown needs, and the currency check an amount needs.
  class MetricQuery
    def initialize(shop:, metric:, time_range:, grain: "total", filters: {})
      @shop = shop
      @metric = metric
      @time_range = time_range
      @grain = grain
      @filters = filters
    end

    def total
      with_statement_timeout { reader.total }
    end

    # @return [Array<Hash>] {period:, amount:} ordered by period, gaps filled with zero
    def series
      with_statement_timeout do
        reader.series.map { |period, amount| { period: period.to_s, amount: amount } }
      end
    end

    # Ranked groups for one dimension, plus the pre-limit group count so the caller can report truncation.
    # @param limit [Integer, nil] nil for every group
    def breakdown(dimension:, limit:)
      with_statement_timeout do
        groups, attributes = reader.breakdown(dimension: dimension)
        rank(groups, limit, attributes)
      end
    end

    # The one currency the range's amounts are in. Nil for a non-money metric, or a range holding nothing.
    def money_currency
      return unless metric.money?
      return @money_currency if defined?(@money_currency)

      @money_currency = single_currency_in_range!
    end

    private

    attr_reader :shop, :metric, :time_range, :grain, :filters

    def reader
      @reader ||= metric.reader.build(
        metric: metric, shop: shop, time_range: time_range, grain: grain, filters: filters,
      )
    end

    def with_statement_timeout(&block)
      metric.catalog.with_statement_timeout(Limits::MAX_EXECUTION_SECONDS, &block)
    rescue QueryCanceled
      raise TimeoutError,
        "Query exceeded the #{Limits::MAX_EXECUTION_SECONDS} second limit. Narrow the range or use a coarser grain."
    end

    RESERVED_ATTRIBUTES = [
      :group,
      :value,
      :formatted,
      :currency,
      :exponent,
      :period_a,
      :period_b,
      :absolute_change,
      :relative_change,
      :relative_change_formatted,
    ].freeze

    # Attributes sit beside the figures in a breakdown or split comparison row, so they may not replace it.
    def checked_attributes(extra)
      clash = extra.keys.map(&:to_sym) & RESERVED_ATTRIBUTES
      return extra if clash.empty?

      raise ArgumentError,
        "#{metric.key}: breakdown attributes #{clash.join(", ")} would replace the row's own fields; rename them"
    end

    def rank(groups, limit, attributes = {})
      ranked = groups
        .reject { |label, _amount| label.blank? }
        .sort_by { |label, amount| [-Value.integer(amount, unit: metric.unit), label.to_s] }

      attributes = (attributes || {}).transform_keys(&:to_s)

      {
        groups: ranked.first(limit || ranked.size).map do |label, amount|
          row = { group: label.to_s, amount: amount }
          extra = attributes[label.to_s]
          extra ? row.merge(attributes: checked_attributes(extra)) : row
        end,
        total_groups: ranked.size,
      }
    end

    # Asked of the period, not the filtered rows: a filter that excludes the older currency
    # does not make the range unambiguous.
    def single_currency_in_range!
      eras = metric.catalog.currency_eras(shop, time_zone: time_range.time_zone, period: time_range.to_time_range)

      if eras.mixed?
        raise MixedCurrencyRangeError,
          "This range spans a change of shop currency (#{eras.summary}), so the amounts in it " \
            "are not all in one currency and cannot be added together. Query the periods either " \
            "side of the change separately, or call breakdown_metric with dimension " \
            "shop_currency for one figure per currency over the range as asked."
      end

      eras.single_currency
    end
  end
end
