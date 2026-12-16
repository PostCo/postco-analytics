# frozen_string_literal: true

module PostcoAnalytics
  # Answers `compare_periods`: one metric for two time ranges side by side, with the absolute
  # and relative difference between them.
  class ComparisonService
    DEFAULT_LIMIT = 25

    def initialize(
      shop:,
      metric:,
      period_a:,
      period_b:,
      correlation_id:,
      dimension: nil,
      limit: nil,
      filters: {}
    )
      @shop = shop
      @metric = metric
      @period_a = period_a
      @period_b = period_b
      @correlation_id = correlation_id
      @dimension = dimension.presence&.to_s
      @limit = limit
      @requested_filters = filters
    end

    # The operation, then this operation's own arguments, then the filters.
    def call
      metric.supports!(:compare, "cannot be compared across periods.")
      refuse_all_time!
      validate_dimension!
      validate_period_order!
      @filters = FilterSet.new(shop: shop, metric: metric).validate!(@requested_filters || {})

      dimension ? grouped_comparison : total_comparison
    end

    private

    attr_reader :shop, :metric, :period_a, :period_b, :dimension, :filters

    def total_comparison
      a = query_for(period_a).total
      b = query_for(period_b).total

      {
        data: {
          period_a: side(period_a, a),
          period_b: side(period_b, b),
          **change(a, b),
          comparability_note: comparability_note,
        },
        meta: envelope(
          row_count: 1,
          empty_reason: data_window.empty_reason(Value.empty?(a) && Value.empty?(b), period_a, period_b),
        ).to_h,
      }
    end

    def grouped_comparison
      rows_a = grouped(period_a)
      rows_b = grouped(period_b)
      groups_a = rows_a.transform_values { |row| row[:amount] }
      groups_b = rows_b.transform_values { |row| row[:amount] }
      labels = (groups_a.keys | groups_b.keys)

      # Ranked by the later period.
      ranked = labels.sort_by do |label|
        [-integer(groups_b.fetch(label, metric.zero)), -integer(groups_a.fetch(label, metric.zero)), label]
      end
      shown = ranked.first(resolved_limit)

      groups = shown.map do |label|
        a = groups_a.fetch(label, metric.zero)
        b = groups_b.fetch(label, metric.zero)
        attributes = (rows_b[label] || rows_a[label])[:attributes] || {}
        { group: label, period_a: value(a), period_b: value(b), **change(a, b) }.merge(attributes)
      end

      # The metric's own total, never the sum of the groups: groups may overlap, leave out rows
      # with a blank value. A split never changes the headline.
      totals_a = query_for(period_a).total
      totals_b = query_for(period_b).total
      # Rows can be missing from every group, and groups can cancel out to a zero total.
      empty = groups.empty? && Value.empty?(totals_a) && Value.empty?(totals_b)

      {
        data: {
          dimension: dimension,
          period_a: side(period_a, totals_a),
          period_b: side(period_b, totals_b),
          **change(totals_a, totals_b),
          groups: groups,
          comparability_note: comparability_note,
        },
        meta: envelope(
          row_count: groups.size,
          truncated: ranked.size > shown.size,
          empty_reason: data_window.empty_reason(empty, period_a, period_b),
        ).to_h,
      }
    end

    # Every group, since one cut from a single period would read as zero there. The limit applies
    # once both periods are ranked together.
    def grouped(period)
      query_for(period)
        .breakdown(dimension: dimension, limit: nil)[:groups]
        .index_by { |row| row[:group] }
    end

    def integer(amount)
      Value.integer(amount, unit: metric.unit)
    end

    def query_for(period)
      MetricQuery.new(shop: shop, metric: metric, time_range: period, filters: filters)
    end

    def side(period, amount)
      { range: period.to_h, **value(amount) }
    end

    def value(amount)
      Value.encode(amount, unit: metric.unit, currency: money_currency)
    end

    # Each period is checked within itself; this also refuses a pair that straddles a change.
    def money_currency
      return @money_currency if defined?(@money_currency)
      return @money_currency = nil unless metric.money?

      codes = [query_for(period_a), query_for(period_b)].filter_map(&:money_currency).uniq

      if codes.size > 1
        raise MixedCurrencyRangeError,
          "The two periods are in different shop currencies (#{boundary_sentence(codes)}), so the " \
            "change between them is not an amount of money. Compare periods that fall on the same " \
            "side of the currency change."
      end

      @money_currency = codes.first || metric.catalog.currency_for(shop)
    end

    def boundary_sentence(codes)
      metric.catalog.currency_eras(
        shop,
        time_zone: period_b.time_zone,
        period: period_a.to_time_range.first..period_b.to_time_range.last,
      ).summary.presence || codes.sort.join(" and ")
    end

    # Over the size of the earlier period, so a rise from a negative figure is positive. Null rather
    # than infinite when the earlier period is zero.
    def change(raw_a, raw_b)
      # An average over no rows is no average at all, so there is nothing to change from or to.
      if metric.average? && (Value.empty?(raw_a) || Value.empty?(raw_b))
        return { absolute_change: nil, relative_change: nil, relative_change_formatted: nil }
      end

      a = integer(raw_a)
      absolute = integer(raw_b) - a
      relative = a.zero? ? nil : (absolute.to_f / a.abs).round(4)

      {
        absolute_change: Value.encode_whole(absolute, unit: metric.unit, currency: money_currency),
        relative_change: relative,
        relative_change_formatted: relative.nil? ? nil : format("%+.1f%%", relative * 100),
      }
    end

    def comparability_note
      @comparability_note ||= Comparability.new(
        period_a: period_a,
        period_b: period_b,
        today: data_window.today,
        first_date: data_window.first_date,
        data_start_name: metric.catalog.data_start_name,
      ).note
    end

    def envelope(row_count:, empty_reason:, truncated: false)
      Envelope.new(
        shop: shop,
        metric: metric,
        time_range: period_b,
        time_basis: metric.time_basis_for(shop),
        correlation_id: @correlation_id,
        grain: "total",
        currency: money_currency,
        row_count: row_count,
        truncated: truncated,
        suppressed_groups: 0,
        empty_reason: empty_reason,
        effective_range: { period_a: period_a.to_h, period_b: period_b.to_h },
      )
    end

    def resolved_limit
      requested = @limit.presence&.to_i || DEFAULT_LIMIT
      raise InvalidArgumentError, "limit must be a positive whole number." if requested < 1

      [requested, Limits::MAX_BREAKDOWN_GROUPS].min
    end

    # Period B's zone, which is the one the envelope reports as `time_zone`.
    def data_window
      @data_window ||= DataWindow.new(shop: shop, catalog: metric.catalog, time_zone: period_b.time_zone)
    end

    def refuse_all_time!
      name = { period_a: period_a, period_b: period_b }.find { |_name, period| period.all_time? }&.first
      return if name.nil?

      raise InvalidArgumentError,
        "#{name} can't be all_time: a comparison needs two periods. Pass start_date and end_date as YYYY-MM-DD."
    end

    def validate_dimension!
      if dimension == BreakdownService::SHOP_CURRENCY && metric.money?
        raise DimensionNotAllowedError,
          "Comparing periods split by 'shop_currency' is not meaningful: a comparison needs both " \
            "periods in one currency. Call breakdown_metric with dimension shop_currency for one " \
            "figure per currency, or compare periods that fall on the same side of the change."
      end

      return if dimension.nil? || metric.dimensions.include?(dimension)

      raise DimensionNotAllowedError,
        "Metric '#{metric.key}' cannot be broken down by '#{dimension}'. " \
          "Supported dimensions are #{metric.dimensions.presence&.join(", ") || "none"}."
    end

    # A is the earlier period; reversed, the change would come back with its sign flipped and
    # nothing in the arguments distinguishes the two intentions.
    def validate_period_order!
      return if period_a.start_date <= period_b.start_date

      raise InvalidArgumentError,
        "period_a must be the earlier period and period_b the later one, and the change is " \
          "reported as period_b against period_a. period_a starts #{period_a.start_date} and " \
          "period_b starts #{period_b.start_date}; swap them."
    end
  end
end
