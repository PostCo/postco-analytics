# frozen_string_literal: true

module PostcoAnalytics
  # One entry in a product's metric catalog. Built by Catalog, which it reads its shared
  # settings back from.
  class Metric
    AGGREGATE_OPERATIONS = [:query, :breakdown, :compare].freeze
    OPERATIONS = (AGGREGATE_OPERATIONS + [:records]).freeze
    GRAINS = (Limits::GRAINS + ["row"]).freeze
    # The routes match only these, so any other key would be listed but never describable.
    KEY_FORMAT = /\A[a-z0-9_.]+\z/

    # The catalogue listing carries these, under the same keys and shapes describe_metric uses.
    SUMMARY_KEYS = [
      :key,
      :summary,
      :unit,
      :class,
      :grains,
      :dimensions,
      :sensitive_dimensions,
      :filters,
      :operations,
      :freshness,
      :point_in_time,
      :all_time,
    ].freeze

    attr_reader :key,
      :catalog,
      :title,
      :summary,
      :description,
      :includes,
      :excludes,
      :unit,
      :data_class,
      :grains,
      :dimensions,
      :filters,
      :operations,
      :reader

    def initialize(
      key:,
      catalog:,
      title:,
      summary:,
      description:,
      includes:,
      excludes:,
      unit:,
      data_class:,
      dimensions:,
      grains:,
      operations:,
      reader: nil,
      additive: false,
      time_basis: nil,
      point_in_time: false,
      all_time: false
    )
      @key = key
      @catalog = catalog
      @title = title
      @summary = summary
      @description = description
      @includes = includes
      @excludes = excludes
      @unit = unit
      @data_class = data_class
      @grains = grains
      @dimensions = dimensions
      @operations = operations
      @reader = reader
      @additive = additive
      @time_basis = time_basis
      @point_in_time = point_in_time
      @all_time = all_time
      # The reader family knows how to apply a filter; the metric declares which it accepts.
      @filters = reader&.accepted_filters || []

      validate_definition!
    end

    def money? = unit == "minor_currency_units"
    def ratio? = unit == "ratio"
    def average? = unit == "average"

    # Whether a day-grain series adds up to the total. Read only by the reader contract tests.
    def additive? = @additive

    # A figure for right now, such as points held: it has no history, so it answers today only.
    def point_in_time? = @point_in_time

    # Whether it answers relative_range all_time, from the catalog's data_start.
    def all_time? = @all_time

    # What no rows at all give.
    def zero = ratio? || average? ? Fraction.zero : 0

    def freshness_basis
      reader&.freshness_basis || Freshness::LIVE
    end

    def available_operations
      operations & catalog.implemented_operations
    end

    def unavailable_operations
      operations - catalog.implemented_operations
    end

    def supports?(operation)
      available_operations.include?(operation)
    end

    # The raising twin of #supports?. `refusal` completes "Metric 'x' …".
    def supports!(operation, refusal)
      return if supports?(operation)

      if unavailable_operations.any?
        raise InvalidArgumentError,
          "Metric '#{key}' is defined for #{unavailable_operations.map(&:to_s).join(", ")}, " \
            "which this API does not serve yet. No operation currently returns it."
      end

      raise InvalidArgumentError, "Metric '#{key}' #{refusal}"
    end

    # The ranges only some metrics take: all_time where offered, and nothing but today for a
    # figure for right now.
    def answers_for!(time_range)
      if time_range.all_time? && !all_time?
        raise InvalidArgumentError, "Metric '#{key}' doesn't offer all_time. Pass start_date and end_date as YYYY-MM-DD."
      end
      return unless point_in_time?

      today = Time.use_zone(time_range.time_zone) { Time.zone.today }
      return if time_range.start_date == today && time_range.end_date == today

      raise InvalidArgumentError,
        "Metric '#{key}' is a figure for right now. Pass start_date and end_date as today's date, #{today}."
    end

    def supports_grain?(grain)
      grains.include?(grain)
    end

    # What describe_metric answers; point_in_time and all_time appear only where true. The listing is sliced out of this, so a field both carry reads the same.
    def to_description(shop:)
      {
        key: key,
        title: title,
        summary: summary,
        description: description,
        includes: includes,
        excludes: excludes,
        time_basis: time_basis_for(shop),
        unit: unit,
        currency: money? ? catalog.currency_for(shop) : nil,
        class: data_class,
        grains: grains,
        dimensions: dimensions,
        sensitive_dimensions: sensitive_dimensions,
        filters: filters,
        operations: available_operations.map(&:to_s),
        unavailable_operations: unavailable_operations.map(&:to_s),
        definition_version: catalog.definition_version,
        freshness: freshness(shop),
        **{ point_in_time: point_in_time?, all_time: all_time? }.select { |_name, offered| offered },
      }
    end

    # What list_metrics answers.
    def to_summary(shop:)
      to_description(shop: shop).slice(*SUMMARY_KEYS)
    end

    def sensitive_dimensions
      dimensions & catalog.sensitive_dimensions
    end

    def freshness(shop)
      { basis: freshness_basis, **catalog.staleness(freshness_basis, shop) }
    end

    def time_basis_for(shop) = @time_basis || catalog.time_basis_for(shop)

    private

    def validate_definition!
      unless key.match?(KEY_FORMAT)
        raise ArgumentError, "#{key.inspect}: a metric key uses only lowercase letters, digits, _ and ."
      end

      unknown_operations = operations.reject { |operation| OPERATIONS.include?(operation) }
      if unknown_operations.any?
        raise ArgumentError,
          "#{key}: unknown operations #{unknown_operations.inspect}; use symbols from #{OPERATIONS.inspect}"
      end

      unknown_grains = grains.reject { |grain| GRAINS.include?(grain) }
      if unknown_grains.any?
        raise ArgumentError, "#{key}: unknown grains #{unknown_grains.inspect}; use strings from #{GRAINS.inspect}"
      end

      unless Value::UNITS.include?(unit)
        raise ArgumentError, "#{key}: unknown unit #{unit.inspect} — known units are #{Value::UNITS.join(", ")}"
      end

      unless @time_basis.nil? || @time_basis.is_a?(String)
        raise ArgumentError, "#{key}: time_basis is the name of a timestamp, as text; got #{@time_basis.inspect}"
      end

      if (operations & AGGREGATE_OPERATIONS).any? && reader.nil?
        raise ArgumentError, "#{key}: #{(operations & AGGREGATE_OPERATIONS).join(", ")} need a reader"
      end

      unknown = reader ? dimensions - reader.supported_dimensions : []
      if unknown.any?
        raise ArgumentError, "#{key}: its reader cannot break down by #{unknown.join(", ")}"
      end

      { point_in_time: @point_in_time, all_time: @all_time }.each do |flag, value|
        next if [true, false].include?(value)

        raise ArgumentError, "#{key}: #{flag} must be true or false, got #{value.inspect}"
      end

      if point_in_time? && (grains != ["total"] || operations.include?(:compare) || additive? || all_time?)
        raise ArgumentError, "#{key}: a point_in_time metric takes grains [\"total\"] and no :compare, additive or all_time"
      end

      raise ArgumentError, "#{key}: an average is not additive" if average? && additive?
      return unless ratio?

      raise ArgumentError, "#{key}: a ratio cannot be compared across periods; drop :compare" if operations.include?(:compare)
      raise ArgumentError, "#{key}: a ratio is not additive" if additive?
    end
  end
end
