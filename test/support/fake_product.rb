# frozen_string_literal: true

# A product with no database: facts live in an array, and each reader answers from it.
module FakeProduct
  Shop = Struct.new(:id, :time_zone, :currency, keyword_init: true)
  Fact = Struct.new(:shop, :at, :amount, :country, :status, :currency, :returned, keyword_init: true)

  class << self
    # A message here makes every reader answer that the shop's data is not ready.
    attr_accessor :not_ready

    def facts = (@facts ||= [])

    def reset!
      @facts = []
      @not_ready = nil
    end

    def record(shop:, at:, amount: 1, country: "MY", status: "completed", currency: nil, returned: false)
      facts << Fact.new(
        shop: shop, at: at, amount: amount, country: country, status: status,
        currency: currency || shop.currency, returned: returned,
      )
    end

    def facts_for(shop, period)
      raise PostcoAnalytics::DataNotReadyError, not_ready if not_ready

      facts.select { |fact| fact.shop.equal?(shop) && period.cover?(fact.at) }
    end
  end

  class Vocabulary
    KINDS = [:countries, :statuses].freeze
    STATUSES = ["completed", "rejected"].freeze

    def initialize(shop:)
      @shop = shop
    end

    def validate!(kind, key, values)
      case kind
      when :countries
        values.map do |value|
          code = value.to_s.strip.upcase
          next code if code.match?(/\A[A-Z]{2}\z/)

          raise PostcoAnalytics::FilterNotAllowedError,
            "'#{value}' is not an ISO 3166-1 alpha-2 country code. Use two-letter codes such as MY or SG."
        end
      when :statuses
        values.map do |value|
          STATUSES.find { |allowed| allowed.casecmp?(value.to_s.strip) } ||
            raise(PostcoAnalytics::FilterNotAllowedError, "'#{value}' is not a known #{key}.")
        end
      end
    end
  end

  CurrencyEras = Struct.new(:currencies) do
    def mixed? = currencies.size > 1
    def single_currency = currencies.one? ? currencies.first : nil
    def summary = currencies.sort.join(" and ").presence
  end

  # Counts, sums or averages facts. Series come from the gem's rollup of `daily`.
  class Facts < PostcoAnalytics::Reader
    include PostcoAnalytics::Reader::DailyRollup

    DIMENSIONS = { "country" => :country, "status" => :status, "shop_currency" => :currency }.freeze
    FILTERS = {
      "country" => PostcoAnalytics::Filter.new(
        kind: :countries, apply: ->(rows, values) { rows.select { |row| values.include?(row.country) } },
      ),
      "status" => PostcoAnalytics::Filter.new(
        kind: :statuses, apply: ->(rows, values) { rows.select { |row| values.include?(row.status) } },
      ),
    }.freeze
    AGGREGATES = [:count, :sum, :average].freeze

    def self.validate_options!(options)
      super
      aggregate = options.fetch(:aggregate, :count)
      return if AGGREGATES.include?(aggregate)

      raise ArgumentError, unknown_option_message(:aggregate, aggregate, AGGREGATES)
    end

    def total = value_of(rows)

    def daily
      rows.group_by { |row| row.at.in_time_zone(time_range.time_zone).to_date }.transform_values { value_of(_1) }
    end

    def breakdown(dimension:)
      field = DIMENSIONS[dimension]
      raise PostcoAnalytics::DimensionNotAllowedError, unsupported_dimension_message(dimension) if field.nil?

      [rows.group_by(&field).transform_values { value_of(_1) }, {}]
    end

    private

    def rows = apply_filters(FakeProduct.facts_for(shop, period_range))

    def value_of(rows)
      case options.fetch(:aggregate, :count)
      when :sum then rows.sum(&:amount)
      when :average then PostcoAnalytics::Fraction.new(numerator: rows.sum(&:amount), denominator: rows.size)
      else rows.size
      end
    end
  end

  # Returned facts over all facts.
  class ReturnRate < PostcoAnalytics::Reader
    include PostcoAnalytics::Reader::DailyRollup

    DIMENSIONS = { "country" => :country }.freeze

    def total = fraction(rows)

    def daily
      rows.group_by { |row| row.at.in_time_zone(time_range.time_zone).to_date }.transform_values { fraction(_1) }
    end

    def breakdown(dimension:)
      field = DIMENSIONS[dimension]
      raise PostcoAnalytics::DimensionNotAllowedError, unsupported_dimension_message(dimension) if field.nil?

      [rows.group_by(&field).transform_values { fraction(_1) }, {}]
    end

    private

    def rows = FakeProduct.facts_for(shop, period_range)

    def fraction(rows)
      PostcoAnalytics::Fraction.new(numerator: rows.count(&:returned), denominator: rows.size)
    end
  end

  # What is open right now, whatever day it was recorded; an open fact expires.
  class OpenFacts < Facts
    EXPIRES_AFTER = 160.days

    private

    def rows
      apply_filters(FakeProduct.facts.select { |fact| fact.shop.equal?(shop) && fact.at <= Time.current && fact.at > EXPIRES_AFTER.ago })
    end
  end

  # A reader reading a nightly table: its freshness basis is registered on the catalog.
  class Nightly < Facts
    FRESHNESS_BASIS = "nightly_rollup"
  end

  def self.definition(**overrides)
    {
      title: "Title",
      summary: "Summary.",
      description: "Description.",
      includes: [],
      excludes: [],
      unit: "count",
      data_class: "aggregate",
      grains: PostcoAnalytics::Limits::GRAINS,
      dimensions: [],
      operations: [:query, :breakdown, :compare],
    }.merge(overrides)
  end

  DEFINITIONS = {
    "fake.orders" => definition(
      title: "Orders",
      dimensions: ["country", "status"],
      reader: Facts.with(accepted_filters: ["country", "status"]),
      additive: true,
    ),
    "fake.revenue" => definition(
      title: "Revenue",
      unit: "minor_currency_units",
      dimensions: ["country", "shop_currency"],
      reader: Facts.with(aggregate: :sum, accepted_filters: ["country"]),
      additive: true,
    ),
    "fake.average_order" => definition(
      title: "Average order",
      unit: "minor_currency_units",
      dimensions: ["country"],
      reader: Facts.with(aggregate: :average, accepted_filters: ["country"]),
    ),
    "fake.rating" => definition(
      title: "Average rating",
      unit: "average",
      dimensions: ["country"],
      reader: Facts.with(aggregate: :average, accepted_filters: ["country"]),
      all_time: true,
    ),
    "fake.open_orders" => definition(
      title: "Open orders",
      grains: ["total"],
      dimensions: ["country"],
      operations: [:query, :breakdown],
      reader: OpenFacts.with(accepted_filters: ["country"]),
      point_in_time: true,
    ),
    "fake.return_rate" => definition(
      title: "Return rate",
      unit: "ratio",
      dimensions: ["country"],
      operations: [:query, :breakdown],
      reader: ReturnRate.with,
    ),
    "fake.nightly_orders" => definition(
      title: "Nightly orders",
      grains: ["total"],
      operations: [:query],
      reader: Nightly.with,
    ),
    "fake.customers" => definition(
      title: "Customers",
      data_class: "identifying",
      grains: ["row"],
      operations: [:records],
    ),
  }.freeze

  def self.catalog(**overrides)
    PostcoAnalytics::Catalog.new(
      definition_version: "2026-12-14.1",
      definitions: DEFINITIONS,
      time_zone: ->(shop) { shop.time_zone },
      time_basis: ->(_shop) { "placed_at" },
      currency: ->(shop) { shop.currency },
      currency_eras: lambda { |shop, time_zone:, period:|
        CurrencyEras.new(FakeProduct.facts_for(shop, period).map(&:currency).uniq)
      },
      data_start: lambda { |shop, time_zone:|
        facts.select { |fact| fact.shop.equal?(shop) }.map { |fact| fact.at.in_time_zone(time_zone).to_date }.min
      },
      data_start_name: "first order",
      data_classes: ["aggregate", "identifying"],
      sensitive_dimensions: ["country"],
      implemented_operations: [:query, :breakdown, :compare],
      filter_vocabulary: Vocabulary,
      freshness: {
        "nightly_rollup" => ->(_shop) { { max_staleness_seconds: 86_400, next_refresh_at: "2026-06-11T02:00:00Z" } },
      },
      **overrides,
    )
  end

  CATALOG = catalog
end
