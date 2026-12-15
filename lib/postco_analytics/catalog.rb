# frozen_string_literal: true

module PostcoAnalytics
  # One product's metric list, and the facts about a shop the gem asks the product for.
  # Everything is checked here, so a mistake stops the application booting.
  class Catalog
    attr_reader :definition_version,
      :data_classes,
      :sensitive_dimensions,
      :implemented_operations,
      :filter_vocabulary,
      :data_start_name,
      :week_start

    # @param definitions [Hash{String => Hash}] metric attributes keyed by metric key
    # @param time_zone [#call] shop -> IANA zone name
    # @param time_basis [#call] shop -> the name of the timestamp a figure is dated by, for
    #   metrics that don't name their own
    # @param currency [#call] shop -> ISO code; needed by a money metric
    # @param currency_eras [#call] (shop, time_zone:, period:) -> a CurrencyEras; defaults to the
    #   shop's one currency for all time (CurrencyEras.single(currency))
    # @param data_start [#call] (shop, time_zone:) -> the first date the shop has data for
    #   any metric, or nil; all_time starts there
    # @param data_start_name [String] what that first date is, as in "this retailer's first return"
    # @param filter_vocabulary [Class] KINDS, and .new(shop:).validate!(kind, key, values)
    # @param freshness [Hash{String => #call}] basis -> shop -> { max_staleness_seconds:, next_refresh_at: }
    # @param statement_timeout [#call] (seconds, &block); raises QueryCanceled when the database cancels
    def initialize(
      definition_version:,
      definitions:,
      time_zone:,
      time_basis:,
      metric_class: Metric,
      data_classes: ["aggregate"],
      sensitive_dimensions: [],
      implemented_operations: Metric::AGGREGATE_OPERATIONS,
      currency: nil,
      currency_eras: nil,
      data_start: nil,
      data_start_name: nil,
      filter_vocabulary: nil,
      freshness: {},
      statement_timeout: nil,
      week_start: :sunday
    )
      @definition_version = definition_version
      @time_zone = time_zone
      @time_basis = time_basis
      @data_classes = data_classes.freeze
      @sensitive_dimensions = sensitive_dimensions.freeze
      @implemented_operations = implemented_operations.freeze
      @currency = currency
      @currency_eras = currency_eras || (currency && CurrencyEras.single(currency))
      @data_start = data_start
      @data_start_name = data_start_name
      @filter_vocabulary = filter_vocabulary
      @freshness = { Freshness::LIVE => ->(_shop) { Freshness::LIVE_STALENESS } }.merge(freshness).freeze
      @statement_timeout = statement_timeout
      @week_start = week_start
      @metrics = definitions.to_h { |key, attributes| [key.to_s, build_metric(metric_class, key.to_s, attributes)] }.freeze

      validate!
      freeze
    end

    def all = @metrics.values
    def keys = @metrics.keys
    def exists?(key) = @metrics.key?(key.to_s)

    def fetch(key)
      @metrics[key.to_s] || raise(
        UnknownMetricError,
        "Unknown metric '#{key}'. Call list_metrics for the valid metric keys.",
      )
    end

    def by_class(data_class)
      return all if data_class.blank?

      unless data_classes.include?(data_class.to_s)
        raise InvalidArgumentError, "Unknown class '#{data_class}'. Valid values are #{data_classes.join(", ")}."
      end

      all.select { |metric| metric.data_class == data_class.to_s }
    end

    def time_zone_for(shop)
      @time_zone.call(shop).presence || raise(ArgumentError, "the catalog's time_zone gave no zone for #{shop.inspect}")
    end

    def time_basis_for(shop) = @time_basis.call(shop)
    def currency_for(shop) = @currency.call(shop)

    def currency_eras(shop, time_zone:, period:)
      @currency_eras.call(shop, time_zone: time_zone, period: period)
    end

    def tracks_data_start? = !@data_start.nil?

    def data_start_for(shop, time_zone:)
      @data_start.call(shop, time_zone: time_zone)
    end

    def staleness(basis, shop) = @freshness.fetch(basis).call(shop)

    def with_statement_timeout(seconds, &block)
      return yield if @statement_timeout.nil?

      @statement_timeout.call(seconds, &block)
    end

    private

    def validate!
      @freshness.each { |basis, hook| validate_freshness_hook!(basis, hook) }
      all.each do |metric|
        validate_data_class!(metric)
        validate_freshness!(metric)
        validate_money!(metric)
        validate_filter_kinds!(metric)
        raise ArgumentError, "#{metric.key}: all_time needs the catalog's data_start" if metric.all_time? && !tracks_data_start?
      end

      return unless tracks_data_start? && data_start_name.blank?

      raise ArgumentError, "a catalog with data_start needs a data_start_name"
    end

    def validate_data_class!(metric)
      return if data_classes.include?(metric.data_class)

      raise ArgumentError, "#{metric.key}: unknown data_class #{metric.data_class.inspect}"
    end

    def validate_freshness!(metric)
      return if @freshness.key?(metric.freshness_basis)

      raise ArgumentError, "#{metric.key}: freshness basis #{metric.freshness_basis.inspect} is not registered"
    end

    # Checked at boot: the hook otherwise first runs in a listing, where it would fail every metric.
    def validate_freshness_hook!(basis, hook)
      return if hook.respond_to?(:call) && takes_one_argument?(hook.respond_to?(:parameters) ? hook : hook.method(:call))

      raise ArgumentError, "freshness #{basis.inspect} must take the shop: ->(shop) { ... }"
    end

    def takes_one_argument?(callable)
      kinds = callable.parameters.map(&:first)
      return false if kinds.include?(:keyreq)
      return false if kinds.count(:req) > 1

      kinds.intersect?([:req, :opt, :rest])
    end

    def validate_money!(metric)
      return unless metric.money?
      return if @currency && @currency_eras

      raise ArgumentError, "#{metric.key}: a money metric needs the catalog's currency and currency_eras"
    end

    # Names the metric in errors Ruby raises itself, such as a missing attribute.
    def build_metric(metric_class, key, attributes)
      metric_class.new(key: key, catalog: self, **attributes)
    rescue ArgumentError => error
      raise if error.message.start_with?(key, key.inspect)

      raise ArgumentError, "#{key}: #{error.message}"
    end

    def validate_filter_kinds!(metric)
      metric.filters.each do |key|
        kind = metric.reader.filter(key).kind
        if filter_vocabulary.nil?
          raise ArgumentError,
            "#{metric.key}: filter #{key} takes #{kind.inspect}; pass the catalog a filter_vocabulary: that knows it"
        end
        next if filter_vocabulary::KINDS.include?(kind)

        raise ArgumentError,
          "#{metric.key}: filter #{key} takes #{kind.inspect}, which the catalog's filter_vocabulary " \
            "does not know. Known kinds are #{filter_vocabulary::KINDS.join(", ")}."
      end
    end
  end
end
