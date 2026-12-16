# frozen_string_literal: true

module PostcoAnalytics
  # Resolves the two mutually exclusive time range forms into one concrete range in the
  # shop's own time zone. Dates, never timestamps.
  class TimeRange
    RELATIVE_RANGES = [
      "last_7_days",
      "last_30_days",
      "last_90_days",
      "last_12_months",
      "this_month",
      "this_quarter",
      "this_year",
      "previous_month",
      "previous_quarter",
      "previous_year",
      "previous_7_days",
      "previous_30_days",
      "previous_90_days",
    ].freeze

    # Apart from the list above, which a product may resolve itself. all_time needs the shop's
    # first date, and a metric that offers it.
    TODAY = "today"
    ALL_TIME = "all_time"

    DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/

    attr_reader :start_date, :end_date, :time_zone, :relative_range

    class << self
      # @param time_zone [String] the shop's IANA zone
      # @param start_date [String, nil] YYYY-MM-DD
      # @param end_date [String, nil] YYYY-MM-DD
      # @param first_date [Date, nil] where all_time starts
      def resolve(time_zone:, relative_range: nil, start_date: nil, end_date: nil, first_date: nil)
        raise ArgumentError, "a time zone is required" if time_zone.blank?

        explicit = start_date.present? || end_date.present?

        if relative_range.present? && explicit
          raise InvalidArgumentError, "Provide either relative_range or start_date and end_date, not both."
        end

        if relative_range.present?
          from_relative(time_zone, relative_range, first_date)
        elsif start_date.present? && end_date.present?
          from_dates(time_zone, start_date, end_date)
        else
          raise InvalidArgumentError,
            "A time range is required: pass relative_range, or both start_date and end_date as YYYY-MM-DD."
        end
      end

      private

      def from_relative(time_zone, relative_range, first_date)
        unless [*RELATIVE_RANGES, TODAY, ALL_TIME].include?(relative_range.to_s)
          raise InvalidArgumentError,
            "Unknown relative_range '#{relative_range}'. Valid values are #{RELATIVE_RANGES.join(", ")}, " \
              "#{TODAY}, and #{ALL_TIME} on a metric that offers it."
        end

        if relative_range.to_s == ALL_TIME && first_date.nil?
          raise InvalidArgumentError, "all_time isn't available here. Pass start_date and end_date as YYYY-MM-DD."
        end

        Time.use_zone(time_zone) do
          today = Time.zone.today
          first, last = relative_bounds(relative_range.to_s, today, first_date)
          new(start_date: first, end_date: last, time_zone: Time.zone.name, relative_range: relative_range.to_s)
        end
      end

      # "last_N_days" includes today; "previous_N_days" is the window immediately before it.
      def relative_bounds(relative_range, today, first_date)
        case relative_range
        when ALL_TIME then [[first_date, today].min, today]
        when TODAY then [today, today]
        when "last_7_days" then [today - 6, today]
        when "last_30_days" then [today - 29, today]
        when "last_90_days" then [today - 89, today]
        when "last_12_months" then [(today - 12.months) + 1, today]
        when "this_month" then [today.beginning_of_month, today]
        when "this_quarter" then [today.beginning_of_quarter, today]
        when "this_year" then [today.beginning_of_year, today]
        when "previous_month" then [(today - 1.month).beginning_of_month, (today - 1.month).end_of_month]
        when "previous_quarter" then [(today - 3.months).beginning_of_quarter, (today - 3.months).end_of_quarter]
        when "previous_year" then [(today - 1.year).beginning_of_year, (today - 1.year).end_of_year]
        when "previous_7_days" then [today - 13, today - 7]
        when "previous_30_days" then [today - 59, today - 30]
        when "previous_90_days" then [today - 179, today - 90]
        end
      end

      def from_dates(time_zone, start_date, end_date)
        first = parse_date(start_date, "start_date")
        last = parse_date(end_date, "end_date")

        if first > last
          raise InvalidArgumentError, "start_date #{first} is after end_date #{last}."
        end

        new(start_date: first, end_date: last, time_zone: time_zone)
      end

      def parse_date(value, param)
        unless value.to_s.match?(DATE_FORMAT)
          raise InvalidArgumentError, "#{param} must be a date in YYYY-MM-DD format, got '#{value}'."
        end

        Date.parse(value.to_s)
      rescue Date::Error
        raise InvalidArgumentError, "#{param} is not a real date: '#{value}'."
      end
    end

    def initialize(start_date:, end_date:, time_zone:, relative_range: nil)
      @start_date = start_date
      @end_date = end_date
      @time_zone = time_zone
      @relative_range = relative_range
      enforce_span!
    end

    def all_time? = relative_range == ALL_TIME

    # The range the queries run against, in the shop's zone. It ends the instant before the next day
    # starts, not at 23:59: where clocks change at midnight, 23:59 comes twice or not at all.
    def to_time_range
      next_day = (end_date + 1).in_time_zone(time_zone)
      start_date.in_time_zone(time_zone)..(next_day - Rational(1, 1_000_000_000))
    end

    def days
      (end_date - start_date).to_i + 1
    end

    def to_h
      { start: start_date.to_s, end: end_date.to_s }
    end

    # Points a series at this grain would produce, checked before running the query.
    def points_for(grain)
      case grain
      when "day" then days
      when "week" then (days / 7.0).ceil + 1
      when "month" then ((end_date.year * 12) + end_date.month) - ((start_date.year * 12) + start_date.month) + 1
      else 1
      end
    end

    private

    def enforce_span!
      return if all_time? || days <= Limits::MAX_RANGE_DAYS

      raise RangeTooLargeError, "Requested range is #{ActiveSupport::NumberHelper.number_to_delimited(days)} days. " \
        "Maximum is #{Limits::MAX_RANGE_DAYS} days. Narrow the range or use a coarser grain."
    end
  end
end
