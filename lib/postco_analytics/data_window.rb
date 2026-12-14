# frozen_string_literal: true

module PostcoAnalytics
  # When a shop's data begins, read in one time zone. A catalog without data_start never
  # reports a range as before onboarding.
  class DataWindow
    def initialize(shop:, catalog:, time_zone:)
      @shop = shop
      @catalog = catalog
      @time_zone = time_zone
    end

    # nil when the shop has no data at all, or the catalog does not track it.
    def first_date
      return @first_date if defined?(@first_date)

      @first_date = @catalog.tracks_data_start? ? @catalog.data_start_for(@shop, time_zone: @time_zone) : nil
    end

    def today
      @today ||= Time.use_zone(@time_zone) { Time.zone.today }
    end

    # True when none of the ranges can hold data: the shop has none, or every range ends before it starts.
    def before_onboarding?(*ranges)
      raise ArgumentError, "at least one range is required" if ranges.empty?
      return false unless @catalog.tracks_data_start?
      return true if first_date.nil?

      ranges.all? { |range| range.end_date < first_date }
    end

    # Nil when the answer is not empty, so a caller can hand it straight to the envelope.
    def empty_reason(empty, *ranges)
      return unless empty
      return "range_before_onboarding" if before_onboarding?(*ranges)

      "no_data"
    end
  end
end
