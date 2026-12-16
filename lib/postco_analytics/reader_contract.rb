# frozen_string_literal: true

module PostcoAnalytics
  # Checks a product runs against its own readers and data. Include it in a Minitest test
  # class and define:
  #
  #   reader_contract_catalog                          -> the product's Catalog
  #   reader_contract_shop(time_zone:)                 -> a new shop in that zone
  #   reader_contract_seed(metric, shop, at:)          -> record one fact the metric counts, at that
  #       time, through the product's real write path (the code that stamps a bucket date, the
  #       nightly rollup), and return the figure that fact alone gives: an Integer, or a Fraction
  #       for a ratio or an average
  #   reader_contract_filter_value(metric, key, shop:) -> a filter value that keeps seeded facts
  #   reader_contract_filter_miss(metric, key, shop:)  -> a filter value that keeps none of them
  #
  # and, where a dimension can be blank (an order without a country):
  #
  #   reader_contract_seed_blank(metric, dimension, shop, at:) -> as reader_contract_seed, but the
  #       fact has no value for that dimension; nil where the dimension always has one, or
  #       where the reader gives blank values a group of their own
  #
  # and, where a figure can be 0 although rows matched (amounts that cancel out):
  #
  #   reader_contract_seed_zero(metric, shop, at:) -> record facts at that time whose figure is 0,
  #       and return that 0; nil where the metric can't be 0 with rows
  module ReaderContract
    ZONES = ["Asia/Kuala_Lumpur", "America/Los_Angeles"].freeze
    DAY = Date.new(2026, 6, 10)
    # Santiago turned midnight back to 23:00 at the end of this day, so this is its second 23:30.
    REPEATED_HOUR_ZONE = "America/Santiago"
    REPEATED_HOUR_DAY = Date.new(2026, 4, 4)
    REPEATED_HOUR_AT = Time.utc(2026, 4, 5, 3, 30).in_time_zone(REPEATED_HOUR_ZONE)
    UNKNOWN = "postco_analytics_unknown"

    def test_reader_contract_has_metrics_to_check
      refute_empty(contract_metrics, "the catalog offers no metric for query, so the kit checks nothing")
    end

    # Catches a reader reading the wrong column, or another shop's rows.
    def test_reader_contract_reads_back_exactly_the_seeded_fact
      contract_metrics.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        other = reader_contract_shop(time_zone: ZONES.first)
        at, range = contract_moment(metric)
        expected = reader_contract_seed(metric, shop, at: at)
        reader_contract_seed(metric, other, at: at)

        assert_equal(
          Value.integer(expected, unit: metric.unit),
          contract_total(metric, shop, range),
          "#{metric.key}: the total is not what the one seeded fact gives (another shop's fact was seeded too)",
        )
      end
    end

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

        contract_split_dimensions(metric).each do |dimension|
          split = contract_compare(metric, shop, period_a, period_b, dimension: dimension)

          assert_equal(
            plain[:data].slice(:period_a, :period_b, :absolute_change, :relative_change),
            split[:data].slice(:period_a, :period_b, :absolute_change, :relative_change),
            "#{metric.key}: splitting by #{dimension} changed the comparison's headline",
          )
        end
      end
    end

    # One fact: every group it lands in holds all of it, and a second shop's fact is in none.
    def test_reader_contract_breaks_one_fact_down_by_every_dimension
      contract_metrics.select { |metric| metric.supports?(:breakdown) }.each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        at, range = contract_moment(metric)
        expected = Value.integer(reader_contract_seed(metric, shop, at: at), unit: metric.unit)
        reader_contract_seed(metric, reader_contract_shop(time_zone: ZONES.first), at: at)

        metric.dimensions.each do |dimension|
          groups = contract_query(metric, shop, range).breakdown(
            dimension: dimension, limit: Limits::MAX_BREAKDOWN_GROUPS,
          )[:groups]

          refute_empty(groups, "#{metric.key}: breakdown by #{dimension} found no group for the seeded fact")
          groups.each do |group|
            assert_equal(
              expected, Value.integer(group[:amount], unit: metric.unit),
              "#{metric.key}: breakdown by #{dimension}, group #{group[:group]} does not hold the one seeded fact",
            )
          end
        end
      end
    end

    # A fact with no value for the dimension is in no group, and still counts in a split's headline.
    def test_reader_contract_keeps_a_blank_fact_in_the_headline_only
      skip("reader_contract_seed_blank is not defined") unless respond_to?(:reader_contract_seed_blank, true)

      contract_metrics.each do |metric|
        contract_split_dimensions(metric).each do |dimension|
          shop = reader_contract_shop(time_zone: ZONES.first)
          at, range = contract_moment(metric)
          expected = reader_contract_seed_blank(metric, dimension, shop, at: at)
          next if expected.nil?

          if metric.supports?(:breakdown)
            groups = contract_query(metric, shop, range).breakdown(dimension: dimension, limit: 1)[:groups]
            assert_empty(groups, "#{metric.key}: a fact with no #{dimension} landed in a group")
          end
          next unless metric.supports?(:compare)

          split = contract_compare(metric, shop, contract_range(DAY - 1, DAY - 1, ZONES.first), range, dimension: dimension)
          assert_equal(
            Value.integer(expected, unit: metric.unit), split[:data][:period_b][:value],
            "#{metric.key}: splitting by #{dimension} left a blank fact out of the headline",
          )
          assert_nil(split[:meta][:empty_reason], "#{metric.key}: split by #{dimension} says no data beside its headline")
        end
      end
    end

    # Rows that add up to 0 are an answer; a range no rows matched, another shop's aside, is not.
    def test_reader_contract_tells_a_real_zero_from_no_rows
      skip("reader_contract_seed_zero is not defined") unless respond_to?(:reader_contract_seed_zero, true)

      seeded = contract_metrics.count do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        at, range = contract_moment(metric)
        figure = reader_contract_seed_zero(metric, shop, at: at)
        next if figure.nil?

        assert_equal(0, figure, "#{metric.key}: reader_contract_seed_zero must give 0")
        assert_contract_zero(metric, shop, range)
        assert_contract_no_rows(metric, shop)
        true
      end

      assert_operator(seeded, :>, 0, "reader_contract_seed_zero seeded no metric, so this checks nothing")
    end

    # Values go through FilterSet as text, as the controller sends them.
    def test_reader_contract_filters_keep_and_drop_the_seeded_fact
      contract_metrics.each do |metric|
        metric.filters.each do |key|
          shop = reader_contract_shop(time_zone: ZONES.first)
          at, range = contract_moment(metric)
          expected = Value.integer(reader_contract_seed(metric, shop, at: at), unit: metric.unit)

          kept = filtered_total(metric, shop, range, key, reader_contract_filter_value(metric, key, shop: shop))
          dropped = filtered_total(metric, shop, range, key, reader_contract_filter_miss(metric, key, shop: shop))

          assert_equal(expected, Value.integer(kept, unit: metric.unit), "#{metric.key}: filter #{key} dropped the fact it should keep")
          assert(Value.empty?(dropped), "#{metric.key}: filter #{key} kept a fact it should drop")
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

    # all_time starts at the catalog's data_start, so a date later than this metric's first fact
    # would quietly leave facts out.
    def test_reader_contract_all_time_reaches_the_metrics_first_fact
      contract_metrics.select(&:all_time?).each do |metric|
        shop = reader_contract_shop(time_zone: ZONES.first)
        expected = reader_contract_seed(metric, shop, at: local_noon(DAY, ZONES.first))
        first = reader_contract_catalog.data_start_for(shop, time_zone: ZONES.first)

        refute_nil(first, "#{metric.key}: data_start is nil for a shop with one seeded fact")
        assert_operator(first, :<=, DAY, "#{metric.key}: data_start is later than its first fact, so all_time leaves it out")
        range = TimeRange.new(start_date: first, end_date: DAY, time_zone: ZONES.first, relative_range: TimeRange::ALL_TIME)
        assert_equal(
          Value.integer(expected, unit: metric.unit),
          Value.integer(contract_query(metric, shop, range).total, unit: metric.unit),
          "#{metric.key}: the total from data_start is not what the one seeded fact gives",
        )
      end
    end

    # A fact just before and just after local midnight lands on its own shop-local day.
    def test_reader_contract_counts_each_day_in_the_shops_time_zone
      ZONES.each do |zone|
        contract_metrics.reject(&:point_in_time?).each do |metric|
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
          next unless metric.supports_grain?("day")

          days = contract_query(metric, shop, contract_range(DAY, DAY + 1, zone), grain: "day").series
          assert_equal(
            [first, second].map { |amount| Value.integer(amount, unit: metric.unit) },
            days.map { |point| Value.integer(point[:amount], unit: metric.unit) },
            "#{metric.key} in #{zone}: the day series cuts days differently from the total",
          )
        end
      end
    end

    def test_reader_contract_counts_the_hour_repeated_at_midnight_on_its_own_day
      contract_metrics.reject(&:point_in_time?).each do |metric|
        shop = reader_contract_shop(time_zone: REPEATED_HOUR_ZONE)
        expected = Value.integer(reader_contract_seed(metric, shop, at: REPEATED_HOUR_AT), unit: metric.unit)
        day = REPEATED_HOUR_DAY
        totals = [day, day + 1].map do |date|
          Value.integer(contract_query(metric, shop, contract_range(date, date, REPEATED_HOUR_ZONE)).total, unit: metric.unit)
        end

        assert_equal([expected, 0], totals, "#{metric.key}: a fact in the hour repeated at midnight is not on its own day only")
        next unless metric.supports_grain?("day")

        days = contract_query(metric, shop, contract_range(day, day + 1, REPEATED_HOUR_ZONE), grain: "day").series
        assert_equal(
          [expected, 0],
          days.map { |point| Value.integer(point[:amount], unit: metric.unit) },
          "#{metric.key}: the day series puts a fact in the hour repeated at midnight on another day",
        )
      end
    end

    private

    def assert_contract_zero(metric, shop, range)
      contract_answers(metric, shop, range).each do |name, data, empty_reason|
        values = data[:series] ? data[:series].map { |point| point[:value] }.uniq : [data[:total][:value]]

        assert_equal([0], values, "#{metric.key}: the #{name} is not 0 for the facts reader_contract_seed_zero recorded")
        assert_nil(empty_reason, "#{metric.key}: the #{name} says no data for rows that add up to 0")
      end
      return unless metric.supports?(:compare)

      comparison = contract_compare(metric, shop, contract_range(DAY - 20, DAY - 15, ZONES.first), range)
      assert_equal(0, comparison[:data][:period_b][:value], "#{metric.key}: a comparison is not 0 for the same facts")
      assert_nil(comparison[:meta][:empty_reason], "#{metric.key}: a comparison says no data for rows that add up to 0")
    end

    # Another shop always has rows there: the seeded shop itself for a figure for right now, which
    # has no earlier range to read.
    def assert_contract_no_rows(metric, seeded_shop)
      other = reader_contract_shop(time_zone: ZONES.first)
      if metric.point_in_time?
        shop = other
        _at, range = contract_moment(metric)
      else
        shop = seeded_shop
        range = contract_range(DAY - 20, DAY - 15, ZONES.first)
        reader_contract_seed_zero(metric, other, at: local_noon(DAY - 17, ZONES.first))
      end

      contract_answers(metric, shop, range).each do |name, _data, empty_reason|
        refute_nil(empty_reason, "#{metric.key}: the #{name} reports rows in a range without any")
      end
    end

    # Each grain's name, data and empty_reason, through the real service.
    def contract_answers(metric, shop, range)
      (metric.grains & Limits::GRAINS).map do |grain|
        answer = QueryService.new(
          shop: shop, metric: metric, time_range: range, grain: grain, correlation_id: "reader-contract",
        ).call
        [grain == "total" ? "total" : "#{grain} series", answer[:data], answer[:meta][:empty_reason]]
      end
    end

    def contract_metrics
      reader_contract_catalog.all.select { |metric| metric.supports?(:query) }
    end

    # A money comparison can't be split by currency.
    def contract_split_dimensions(metric)
      metric.money? ? metric.dimensions - [BreakdownService::SHOP_CURRENCY] : metric.dimensions
    end

    # When to seed one fact, and the range that reads it. A figure for right now is seeded now and
    # read today: a fixed past day would expire as time passes.
    def contract_moment(metric)
      return [local_noon(DAY, ZONES.first), contract_range(DAY, DAY, ZONES.first)] unless metric.point_in_time?

      [Time.current, TimeRange.resolve(time_zone: ZONES.first, relative_range: "today")]
    end

    # A figure for right now goes through the service, so its today-only rule runs too.
    def contract_total(metric, shop, range)
      return Value.integer(contract_query(metric, shop, range).total, unit: metric.unit) unless metric.point_in_time?

      QueryService.new(shop: shop, metric: metric, time_range: range, correlation_id: "reader-contract")
        .call[:data][:total][:value]
    end

    def contract_query(metric, shop, range, grain: "total", filters: {})
      MetricQuery.new(shop: shop, metric: metric, time_range: range, grain: grain, filters: filters)
    end

    def filtered_total(metric, shop, range, key, value)
      filters = FilterSet.new(shop: shop, metric: metric).validate!(key => [value.to_s])
      contract_query(metric, shop, range, filters: filters).total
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
