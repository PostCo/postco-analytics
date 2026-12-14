# frozen_string_literal: true

module PostcoAnalytics
  # A family of metrics a product can answer. The family declares the dimensions and filters it
  # can apply; a metric names a subset of the filters through `.with(accepted_filters: [...])`.
  #
  # A reader returns finished numbers: `total`, `series` and `breakdown(dimension:)`.
  class Reader
    DIMENSIONS = {}.freeze
    FILTERS = {}.freeze
    FRESHNESS_BASIS = Freshness::LIVE

    class << self
      def supported_dimensions = self::DIMENSIONS.keys
      def supported_filters = self::FILTERS.keys
      def freshness_basis = self::FRESHNESS_BASIS

      # Validated here so a definition naming an option that does not exist stops the
      # application booting instead of failing the first request for that metric.
      def with(**options)
        validate_options!(options)
        Blueprint.new(self, options.freeze).freeze
      end

      # Families override to refuse configuration they cannot honour, and call super.
      def validate_options!(options)
        unknown = Array(options[:accepted_filters]) - supported_filters
        return if unknown.none?

        raise ArgumentError, unknown_option_message(:accepted_filters, unknown, supported_filters)
      end

      def unknown_option_message(name, value, known)
        "#{self.name}: unknown #{name} #{value.inspect} — " \
          "known values are #{known.presence&.join(", ") || "none"}"
      end
    end

    def initialize(metric:, shop:, time_range:, grain:, filters:, **options)
      @metric = metric
      @shop = shop
      @time_range = time_range
      @grain = grain
      @filters = filters
      @options = options
    end

    def total = raise(NotImplementedError)
    def series = raise(NotImplementedError)

    # @return [Array(Hash, Hash)] the groups, and any per-group attributes to carry alongside
    def breakdown(dimension:) = raise(NotImplementedError)

    private

    attr_reader :metric, :shop, :time_range, :grain, :filters, :options

    # Walks the family's handlers rather than the filters sent, so predicates apply in a fixed
    # order and an undeclared filter cannot reach the query.
    def apply_filters(scope)
      self.class::FILTERS.reduce(scope) do |filtered, (key, handler)|
        next filtered unless filters.key?(key)

        instance_exec(filtered, filter_values(key), &handler.apply)
      end
    end

    def merge_series(first, second)
      first.merge(second) { |_period, a, b| a.to_i + b.to_i }
    end

    def filter_values(key)
      Array.wrap(filters[key])
    end

    def period_range
      @period_range ||= time_range.to_time_range
    end

    def unsupported_dimension_message(dimension)
      "Metric '#{metric.key}' cannot be broken down by '#{dimension}'. " \
        "Supported dimensions are #{metric.dimensions.presence&.join(", ") || "none"}."
    end

    # Opt-in series for a reader that defines `daily`: { Date => value } per shop-local day.
    module DailyRollup
      def series
        days = daily
        fractions = metric.ratio? || days.each_value.any?(Fraction)

        Rollup.series(
          days,
          time_range: time_range,
          grain: grain,
          week_start: metric.catalog.week_start,
          zero: fractions ? Fraction.zero : 0,
        )
      end

      def daily = raise(NotImplementedError)
    end

    # Holds the configuration to build a reader. Created with `Reader.with`.
    Blueprint = Struct.new(:reader_class, :options) do
      def build(metric:, shop:, time_range:, grain:, filters:)
        reader_class.new(
          metric: metric,
          shop: shop,
          time_range: time_range,
          grain: grain,
          filters: filters,
          **options,
        )
      end

      def supported_dimensions = reader_class.supported_dimensions
      def supported_filters = reader_class.supported_filters
      def freshness_basis = reader_class.freshness_basis

      def filter(key)
        reader_class::FILTERS[key]
      end

      # The filter keys this metric admits, a subset of what its family can apply.
      def accepted_filters
        Array(options[:accepted_filters]).freeze
      end
    end
  end
end
