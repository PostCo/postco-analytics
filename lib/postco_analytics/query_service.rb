# frozen_string_literal: true

module PostcoAnalytics
  # Answers `query_metric`: one metric over a time range, as a total or as a series.
  class QueryService
    def initialize(shop:, metric:, time_range:, correlation_id:, grain: "total", filters: {})
      @shop = shop
      @metric = metric
      @time_range = time_range
      @correlation_id = correlation_id
      @grain = (grain.presence || "total").to_s
      @requested_filters = filters
    end

    # The operation, then the range, then this operation's own argument, then the filters.
    def call
      metric.supports!(:query, "cannot be queried over time.")
      metric.answers_for!(time_range)
      validate_grain!
      @filters = FilterSet.new(shop: shop, metric: metric).validate!(@requested_filters || {})

      grain == "total" ? total_response : series_response
    end

    private

    attr_reader :shop, :metric, :time_range, :grain, :filters

    def query
      @query ||= MetricQuery.new(
        shop: shop,
        metric: metric,
        time_range: time_range,
        grain: grain,
        filters: filters,
      )
    end

    def total_response
      amount = query.total
      {
        data: { total: encode(amount) },
        meta: envelope(row_count: 1, empty_reason: data_window.empty_reason(Value.empty?(amount), time_range)).to_h,
      }
    end

    def series_response
      points = query.series
      truncated = points.size > Limits::MAX_SERIES_POINTS
      points = points.first(Limits::MAX_SERIES_POINTS) if truncated

      data = points.map { |point| { period: point[:period] }.merge(encode(point[:amount])) }
      empty = points.all? { |point| Value.empty?(point[:amount]) }

      {
        data: { series: data },
        meta: envelope(
          row_count: data.size,
          truncated: truncated,
          empty_reason: data_window.empty_reason(empty, time_range),
        ).to_h,
      }
    end

    def encode(amount)
      Value.encode(amount, unit: metric.unit, currency: money_currency)
    end

    # Memoized here too: `encode` runs once per series point.
    def money_currency
      return @money_currency if defined?(@money_currency)
      return @money_currency = nil unless metric.money?

      @money_currency = query.money_currency || metric.catalog.currency_for(shop)
    end

    def envelope(row_count:, empty_reason:, truncated: false)
      Envelope.new(
        shop: shop,
        metric: metric,
        time_range: time_range,
        time_basis: metric.time_basis_for(shop),
        correlation_id: @correlation_id,
        grain: grain,
        row_count: row_count,
        truncated: truncated,
        empty_reason: empty_reason,
        currency: money_currency,
      )
    end

    def data_window
      @data_window ||= DataWindow.new(shop: shop, catalog: metric.catalog, time_zone: time_range.time_zone)
    end

    def validate_grain!
      unless Limits::GRAINS.include?(grain)
        raise InvalidArgumentError, "Unknown grain '#{grain}'. Valid values are #{Limits::GRAINS.join(", ")}."
      end

      unless metric.supports_grain?(grain)
        raise GrainNotSupportedError, "Metric '#{metric.key}' does not support grain '#{grain}'. " \
          "Supported grains are #{metric.grains.join(", ")}."
      end

      points = time_range.points_for(grain)
      return if points <= Limits::MAX_SERIES_POINTS

      raise RangeTooLargeError, "A #{grain} series over this range would return #{points} points. " \
        "Maximum is #{Limits::MAX_SERIES_POINTS}. Narrow the range or use a coarser grain."
    end
  end
end
