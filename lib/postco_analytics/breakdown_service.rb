# frozen_string_literal: true

module PostcoAnalytics
  # Answers `breakdown_metric`: one metric for a time range split by a single dimension,
  # ranked largest to smallest.
  class BreakdownService
    DEFAULT_LIMIT = 25

    # The one dimension whose group label is the currency its amounts are in.
    SHOP_CURRENCY = "shop_currency"

    def initialize(shop:, metric:, time_range:, dimension:, correlation_id:, limit: nil, filters: {})
      @shop = shop
      @metric = metric
      @time_range = time_range
      @dimension = dimension.to_s
      @correlation_id = correlation_id
      @limit = limit
      @requested_filters = filters
    end

    # The operation, then the range, then this operation's own argument, then the filters.
    def call
      metric.supports!(:breakdown, "cannot be broken down.")
      metric.answers_for!(time_range)
      validate_dimension!
      @filters = FilterSet.new(shop: shop, metric: metric).validate!(@requested_filters || {})

      result = query.breakdown(dimension: dimension, limit: resolved_limit)
      groups = result[:groups]
      truncated = result[:total_groups] > groups.size

      {
        data: {
          dimension: dimension,
          groups: groups.map do |group|
            row = { group: group[:group] }.merge(encode(group[:amount], currency: currency_for(group)))
            group[:attributes] ? row.merge(group[:attributes]) : row
          end,
        },
        meta: envelope(
          row_count: groups.size,
          truncated: truncated,
          empty_reason: data_window.empty_reason(groups.empty?, time_range),
        ).to_h,
      }
    end

    private

    attr_reader :shop, :metric, :time_range, :dimension, :filters

    def query
      @query ||= MetricQuery.new(
        shop: shop,
        metric: metric,
        time_range: time_range,
        filters: filters,
      )
    end

    # Over the cap returns the cap with `truncated` set. A currency split ignores the limit:
    # a truncated one answers nothing.
    def resolved_limit
      requested = @limit.presence&.to_i || DEFAULT_LIMIT

      if requested < 1
        raise InvalidArgumentError, "limit must be a positive whole number."
      end

      return Limits::MAX_BREAKDOWN_GROUPS if per_group_currency?

      [requested, Limits::MAX_BREAKDOWN_GROUPS].min
    end

    def encode(amount, currency:)
      Value.encode(amount, unit: metric.unit, currency: currency)
    end

    # Nothing is added across a currency change here, so the guard is skipped and each group carries its own code.
    def per_group_currency?
      metric.money? && dimension == SHOP_CURRENCY
    end

    def currency_for(group)
      per_group_currency? ? group[:group] : money_currency
    end

    # Memoized here too: `encode` runs once per group.
    def money_currency
      return @money_currency if defined?(@money_currency)
      return @money_currency = nil if per_group_currency? || !metric.money?

      @money_currency = query.money_currency || metric.catalog.currency_for(shop)
    end

    def envelope(row_count:, truncated:, empty_reason:)
      Envelope.new(
        shop: shop,
        metric: metric,
        time_range: time_range,
        time_basis: metric.time_basis_for(shop),
        correlation_id: @correlation_id,
        grain: "total",
        currency: money_currency,
        mixed_currency: per_group_currency?,
        row_count: row_count,
        truncated: truncated,
        suppressed_groups: 0,
        empty_reason: empty_reason,
      )
    end

    def data_window
      @data_window ||= DataWindow.new(shop: shop, catalog: metric.catalog, time_zone: time_range.time_zone)
    end

    def validate_dimension!
      return if metric.dimensions.include?(dimension)

      raise DimensionNotAllowedError,
        "Metric '#{metric.key}' cannot be broken down by '#{dimension}'. " \
          "Supported dimensions are #{metric.dimensions.presence&.join(", ") || "none"}."
    end
  end
end
