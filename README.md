# postco_analytics

The analytics API every PostCo product serves to the MCP Worker: list, describe, query, break down
and compare metrics. Extracted from Tapir's `Analytics::Internal`; answers, messages and error codes
are Tapir's.

A product writes two things: readers that return its numbers, and a catalog that lists its metrics.
The gem owns dates, validation, ranking, change math, value encoding, the envelope and the endpoints.

## Readers

A reader family declares the dimensions and filters it can apply and returns finished numbers.

```ruby
class Orders < PostcoAnalytics::Reader
  DIMENSIONS = { "country" => :country_code }.freeze
  FILTERS = {
    "country" => PostcoAnalytics::Filter.new(kind: :countries, apply: ->(scope, codes) { scope.where(country_code: codes) }),
  }.freeze

  def total = scope.count
  def series = ... # { period_start => value }, zero-filled, in the shop's zone
  def breakdown(dimension:) = [scope.group(DIMENSIONS.fetch(dimension)).count, {}]

  private

  def scope = apply_filters(shop.orders.where(placed_at: period_range))
end
```

A reader that has values per shop-local day can include `PostcoAnalytics::Reader::DailyRollup`,
define `daily` (`{ Date => value }`), and get `series` for day, week and month.

A ratio metric (`unit: "ratio"`) returns `PostcoAnalytics::Fraction.new(numerator:, denominator:)`;
the gem divides once and reports ten-thousandths (`exponent: 4`). Ratios cannot offer `compare`.
An average amount of money (revenue per order) is a money metric whose reader returns a
`Fraction` of money over a count; the gem divides once into whole minor units, rounding half to
even. Return the two parts, not a divided amount, so weeks, months and totals divide the sums.

## Catalog

```ruby
CATALOG = PostcoAnalytics::Catalog.new(
  definition_version: "2026-12-14.1",
  definitions: {
    "shop.orders" => {
      title: "Orders", summary: "...", description: "...", includes: [], excludes: [],
      unit: "count", data_class: "aggregate", grains: %w[total day week month],
      dimensions: ["country"], operations: [:query, :breakdown, :compare],
      reader: Orders.with(accepted_filters: ["country"]), additive: true,
    },
  },
  time_zone: ->(shop) { shop.iana_timezone },
  time_basis: ->(_shop) { "placed_at" },
  filter_vocabulary: FilterVocabulary,
)
```

Money metrics also need `currency:` and `currency_eras:`. See `Catalog#initialize` for every option.
Mistakes in a definition raise at boot.

## Endpoints

```ruby
class Api::AnalyticsController < ActionController::API
  include PostcoAnalytics::Controller
  # authenticate first, then define analytics_catalog, analytics_shop, correlation_id,
  # authorize_analytics_metric!(metric) and analytics_metric_listed?(metric)
end

# config/routes.rb
namespace :analytics, defaults: { format: :json } do
  namespace :v1 do
    PostcoAnalytics::Routes.draw(self, controller: "/api/analytics")
  end
end
```

Money is formatted with the product's `Money` defaults; Tapir's are `sign_before_symbol: true`.

## Reader contract

```ruby
class AnalyticsReaderContractTest < ActiveSupport::TestCase
  include PostcoAnalytics::ReaderContract
  # define reader_contract_catalog, reader_contract_shop(time_zone:),
  # reader_contract_seed(metric, shop, at:) and reader_contract_filter_value(metric, key)
end
```

It checks that days are cut at the shop's local midnight, that a month bucket matches the
total over the same days (so an average is not added up day by day), that an additive
metric's series adds up to its total, and that declared dimensions and filters work.

## Development

```sh
bundle install
bundle exec rake test
```
