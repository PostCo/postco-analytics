# frozen_string_literal: true

module PostcoAnalytics
  # Buckets daily values into the grain asked for, zero-filled across the range. Only for
  # values that may be added together: counts, money, Sums, and the two parts of a Fraction.
  module Rollup
    extend self

    # @param daily [Hash{Date => Integer, Sum, Fraction}] one value per shop-local day
    # @return [Hash{Date => Integer, Sum, Fraction}] the first day of each bucket, in order
    # @param zero [Integer, Fraction] the value of a bucket with no days in it
    def series(daily, time_range:, grain:, week_start:, zero: 0)
      sums = {}

      daily.each do |date, amount|
        next unless date.between?(time_range.start_date, time_range.end_date)

        key = bucket(date, grain, week_start)
        sums[key] = sums.key?(key) ? sums[key] + amount : amount
      end

      bucket_starts(time_range, grain, week_start).index_with { |start| sums.fetch(start, zero) }
    end

    def bucket(date, grain, week_start)
      case grain
      when "day" then date
      when "week" then date.beginning_of_week(week_start)
      when "month" then date.beginning_of_month
      else raise ArgumentError, "cannot roll up into grain #{grain.inspect}"
      end
    end

    private

    def bucket_starts(time_range, grain, week_start)
      first = bucket(time_range.start_date, grain, week_start)
      last = bucket(time_range.end_date, grain, week_start)
      step = { "day" => 1.day, "week" => 1.week, "month" => 1.month }.fetch(grain)

      starts = []
      cursor = first
      while cursor <= last
        starts << cursor
        cursor += step
      end
      starts
    end
  end
end
