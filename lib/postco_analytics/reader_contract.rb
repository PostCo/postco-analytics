# frozen_string_literal: true

module PostcoAnalytics
  # Checks a product runs against its own readers and data. Include it in a Minitest test
  # class and define:
  #
  #   reader_contract_catalog                     -> the product's Catalog
  #   reader_contract_shop(time_zone:)            -> a new shop in that zone
  #   reader_contract_seed(metric, shop, at:)     -> record one fact the metric counts, at that time,
  #                                                  and run any rollup that has to see it
  #   reader_contract_filter_value(metric, key)   -> a value the filter accepts
  module ReaderContract
    ZONES = ["Asia/Kuala_Lumpur", "America/Los_Angeles"].freeze
    DAY = Date.new(2026, 6, 10)
    UNKNOWN = "postco_analytics_unknown"

    def test_reader_contract_series_adds_up_to_the_total_for_an_additive_metric
      contract_metrics.select(&:additive?).each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        [DAY - 20, DAY - 3, DAY].each { |day| reader_contract_seed(metric, shop, at: local_noon(day, ZONES.first)) }
        range = contract_range(DAY - 27, DAY, ZONES.first)
        total = Value.integer(contract_query(metric, shop, range).total, unit: metric.unit)

        refute_equal(0, total, "#{metric.key}: the seeded facts gave a zero total")
        (metric.grains - ["total"]).each do |grain|
          series = contract_query(metric, shop, range, grain: grain).series
          sum = series.sum { |point| Value.integer(point[:amount], unit: metric.unit) }

          assert_equal(total, sum, "#{metric.key}: the #{grain} series does not add up to the total")
        end
      end
    end

    # Holds for sums and averages alike: a month bucket is worked out from its parts, the same
    # way as the total, so adding up already-divided daily averages fails here.
    def test_reader_contract_month_bucket_matches_the_total_within_one_month
      contract_metrics.select { |metric| metric.supports_grain?("month") }.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        [DAY - 3, DAY].each { |day| reader_contract_seed(metric, shop, at: local_noon(day, ZONES.first)) }
        range = contract_range(DAY - 5, DAY, ZONES.first)

        total = contract_query(metric, shop, range).total
        buckets = contract_query(metric, shop, range, grain: "month").series

        refute(Value.empty?(total), "#{metric.key}: the seeded facts gave an empty total")
        assert_equal(1, buckets.size, "#{metric.key}: a range inside one month gave #{buckets.size} month buckets")
        assert_equal(
          Value.integer(total, unit: metric.unit),
          Value.integer(buckets.first[:amount], unit: metric.unit),
          "#{metric.key}: the month bucket differs from the total over the same days",
        )
      end
    end

    # Runs the real comparison end to end, so the catalog's hooks are exercised too, and a split
    # must leave the headline as the unsplit comparison gives it.
    def test_reader_contract_compares_each_metric_end_to_end
      contract_metrics.select { |metric| metric.supports?(:compare) }.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        [DAY - 40, DAY].each { |day| reader_contract_seed(metric, shop, at: local_noon(day, ZONES.first)) }
        period_a = contract_range(DAY - 45, DAY - 31, ZONES.first)
        period_b = contract_range(DAY - 14, DAY, ZONES.first)
        plain = contract_compare(metric, shop, period_a, period_b)

        comparable = metric.money? ? metric.dimensions - [BreakdownService::SHOP_CURRENCY] : metric.dimensions
        comparable.each do |dimension|
          split = contract_compare(metric, shop, period_a, period_b, dimension: dimension)

          assert_equal(
            plain[:data].slice(:period_a, :period_b, :absolute_change, :relative_change),
            split[:data].slice(:period_a, :period_b, :absolute_change, :relative_change),
            "#{metric.key}: splitting by #{dimension} changed the comparison's headline",
          )
        end
      end
    end

    def test_reader_contract_accepts_every_declared_dimension
      contract_metrics.select { |metric| metric.supports?(:breakdown) }.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        reader_contract_seed(metric, shop, at: local_noon(DAY, ZONES.first))

        metric.dimensions.each do |dimension|
          result = contract_query(metric, shop, contract_range(DAY, DAY, ZONES.first)).breakdown(
            dimension: dimension, limit: Limits::MAX_BREAKDOWN_GROUPS,
          )

          assert_kind_of(Array, result[:groups], "#{metric.key}: breakdown by #{dimension}")
        end
      end
    end

    def test_reader_contract_accepts_every_declared_filter
      contract_metrics.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)

        metric.filters.each do |key|
          filters = FilterSet.new(shop: shop, metric: metric).validate!(key => [reader_contract_filter_value(metric, key)])

          contract_query(metric, shop, contract_range(DAY, DAY, ZONES.first), filters: filters).total
        end
      end
    end

    def test_reader_contract_refuses_an_unknown_dimension
      contract_metrics.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)

        assert_raises(DimensionNotAllowedError, "#{metric.key}: accepted an unknown dimension") do
          contract_query(metric, shop, contract_range(DAY, DAY, ZONES.first)).breakdown(dimension: UNKNOWN, limit: 1)
        end
      end
    end

    def test_reader_contract_refuses_an_unknown_filter
      contract_metrics.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)

        assert_raises(FilterNotAllowedError, "#{metric.key}: accepted an unknown filter") do
          FilterSet.new(shop: shop, metric: metric).validate!(UNKNOWN => ["x"])
        end
      end
    end

    # A fact just before and just after local midnight lands on its own shop-local day.
    def test_reader_contract_counts_each_day_in_the_shops_time_zone
      ZONES.each do |zone|
        contract_metrics.each do |metric|
          shop = reader_contract_shop(time_zone: zone)
          reader_contract_seed(metric, shop, at: local_time(DAY, zone, 23, 30))
          reader_contract_seed(metric, shop, at: local_time(DAY + 1, zone, 0, 30))

          first = contract_query(metric, shop, contract_range(DAY, DAY, zone)).total
          second = contract_query(metric, shop, contract_range(DAY + 1, DAY + 1, zone)).total

          refute(Value.empty?(first), "#{metric.key} in #{zone}: nothing on #{DAY}")
          assert_equal(
            Value.integer(second, unit: metric.unit),
            Value.integer(first, unit: metric.unit),
            "#{metric.key} in #{zone}: the two days differ",
          )
        end
      end
    end

    private

    def contract_metrics
      reader_contract_catalog.all.select { |metric| metric.supports?(:query) }
    end

    def contract_query(metric, shop, range, grain: "total", filters: {})
      MetricQuery.new(shop: shop, metric: metric, time_range: range, grain: grain, filters: filters)
    end

    def contract_compare(metric, shop, period_a, period_b, dimension: nil)
      ComparisonService.new(
        shop: shop, metric: metric, period_a: period_a, period_b: period_b,
        correlation_id: "reader-contract", dimension: dimension,
      ).call
    end

    def contract_range(first, last, zone)
      TimeRange.new(start_date: first, end_date: last, time_zone: zone)
    end

    def local_noon(day, zone) = local_time(day, zone, 12, 0)

    def local_time(day, zone, hour, minute)
      ActiveSupport::TimeZone[zone].local(day.year, day.month, day.day, hour, minute)
    end
  end
end
