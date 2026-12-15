# postco_analytics

The analytics API every PostCo product serves to the MCP Worker: list, describe, query, break down
and compare metrics. Extracted from Tapir's `Analytics::Internal`; answers, messages and error codes
are Tapir's.

A product writes two things: readers that return its numbers, and a catalog that lists its metrics.
The gem owns dates, validation, ranking, change math, value encoding, the envelope and the endpoints.

## Install

```ruby
# Gemfile
gem "postco_analytics", git: "https://github.com/PostCo/postco-analytics.git"
```

Set Money's defaults once, app-wide, as Tapir does; the gem formats every amount with them. The gem puts
the minus sign first in every currency itself:

```ruby
Money.locale_backend = :currency
Money.rounding_mode = BigDecimal::ROUND_HALF_EVEN
```

## Readers

A reader family declares the dimensions and filters it can apply and returns raw figures. It never
divides or formats.

```ruby
class Orders < PostcoAnalytics::Reader
  include PostcoAnalytics::Reader::DailyRollup

  DIMENSIONS = { "country" => :country_code }.freeze
  FILTERS = {
    "country" => PostcoAnalytics::Filter.new(kind: :countries, apply: ->(scope, codes) { scope.where(country_code: codes) }),
  }.freeze

  def total = scope.count
  def daily = scope.group(:local_date).count # { Date => value }, one per shop-local day
  def breakdown(dimension:) = [scope.group(DIMENSIONS.fetch(dimension)).count, {}]

  private

  def scope = apply_filters(shop.orders.where(local_date: time_range.start_date..time_range.end_date))
end
```

What a reader returns:

| Method | Returns |
|---|---|
| `total` | one figure |
| `daily` (with `DailyRollup`) | `{ Date => figure }` per shop-local day; the gem buckets it into day, week (from `week_start`, Sunday by default) and month, zero-filled |
| `series` (without `DailyRollup`) | `{ Date => figure }`, every bucket of the range, keyed by its first day |
| `breakdown(dimension:)` | `[{ label => figure }, { label => { name: ... } }]`: the groups, and attributes shown beside each group (keys matched as text; they may not be `group`, `value`, `formatted`, `currency` or `exponent`) |

A figure is one of:

| Unit | Figure |
|---|---|
| `count` | Integer |
| `minor_currency_units` | Integer in cents, never a `Money` object or a Float |
| `minor_currency_units`, an average | `PostcoAnalytics::Fraction.new(numerator: cents, denominator: count)` |
| `average` | `PostcoAnalytics::Fraction.new(numerator: sum, denominator: count)`, shown to one decimal (`4.4`) |
| `ratio` | `PostcoAnalytics::Fraction.new(numerator: part, denominator: whole)` |

The gem divides a Fraction once, at the end, per total, bucket and group: an average amount of money
into whole cents (half to even), an `average` into tenths (half up, `exponent: 1`), a ratio into
ten-thousandths (`exponent: 4`). Return the parts, never a divided figure, so weeks, months and
totals divide the sums. A ratio cannot offer `compare`. An `average` can: the change is between the
two figures as shown, and is null when only one period has rows.

Inside a reader: `shop`, `metric`, `time_range` (`start_date`, `end_date`, `time_zone`),
`period_range` (the range as zoned times), `filters` and `filter_values(key)` (the validated
values), `options` (from `.with(...)`), and `apply_filters(scope)`, which runs each declared
filter's `apply` on the reader. A reader that takes filters another way can read `filter_values`
and skip `apply_filters`. Declare extra `.with` options by overriding `self.validate_options!`.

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

Operations are symbols (`:query`, `:breakdown`, `:compare`, `:records`), grains are strings
(`total`, `day`, `week`, `month`, `row`), keys use lowercase letters, digits, `_` and `.`.
`additive: true` marks a count or sum whose series must add up to its total. Mistakes raise at boot.

| Hook | Called as | Returns |
|---|---|---|
| `time_zone:` | `(shop)` | IANA zone name, such as `"Asia/Kuala_Lumpur"` |
| `time_basis:` | `(shop)` | the name of the timestamp figures are dated by |
| `currency:` | `(shop)` | ISO code; needed by money metrics |
| `currency_eras:` | `(shop, time_zone:, period:)` | a `PostcoAnalytics::CurrencyEras`; optional, defaults to the shop's one currency for all time |
| `data_start:` | `(shop, time_zone:)` | the first date the shop has data, or nil; with `data_start_name:` ("first order") |
| `filter_vocabulary:` | a class: `KINDS`, `.new(shop:)`, `#validate!(kind, key, values)` | the accepted values, normalised, as a non-empty Array; raise `PostcoAnalytics::FilterNotAllowedError` for a bad one. Values arrive as text |
| `freshness:` | `{ basis => -> { ... } }` | `{ max_staleness_seconds:, next_refresh_at: }` for each reader's `FRESHNESS_BASIS` |
| `statement_timeout:` | `(seconds, &block)` | runs the block under a database timeout; raise `PostcoAnalytics::QueryCanceled` when it fires |
| `week_start:` | a symbol | the first day of a week bucket; `:sunday` by default |

## Endpoints

```ruby
class Api::AnalyticsController < ActionController::API
  include PostcoAnalytics::Controller

  private

  def analytics_catalog = CATALOG
  def analytics_shop = current_shop
  def correlation_id = request.request_id
  def analytics_metric_listed?(metric) = true

  def authorize_analytics_metric!(metric)
    raise PostcoAnalytics::InsufficientScopeError, "This key cannot read #{metric.key}." unless allowed?(metric)
  end
end

# config/routes.rb
namespace :analytics, defaults: { format: :json } do
  namespace :v1 do
    PostcoAnalytics::Routes.draw(self, controller: "/api/analytics")
  end
end
```

Raise only `PostcoAnalytics::Error` subclasses from these hooks; anything else is a 500. Declare a
controller-wide `rescue_from StandardError` before including the concern, or it hides the gem's errors.

## Reader contract

A Minitest kit a product runs against its own readers and data.

```ruby
class AnalyticsReaderContractTest < ActiveSupport::TestCase
  include PostcoAnalytics::ReaderContract

  def reader_contract_catalog = CATALOG
  def reader_contract_shop(time_zone:) = create(:shop, time_zone: time_zone)

  # Record one fact through the real write path, and return what that fact alone gives.
  def reader_contract_seed(metric, shop, at:)
    create(:order, shop: shop, placed_at: at, total_cents: 1_500)
    RollupJob.perform_now(shop, at.to_date)
    metric.money? ? 1_500 : 1
  end

  def reader_contract_filter_value(metric, key, shop:) = "MY" # keeps the seeded fact
  def reader_contract_filter_miss(metric, key, shop:) = "SG"  # keeps none
end
```

For every metric it checks that:
- the total is exactly the seeded fact, with another shop's fact present;
- days are cut at the shop's local midnight, in the total and in the day series;
- a month bucket equals the total over the same days, so an average is not added up day by day;
- an additive metric's series adds up to its total;
- every dimension puts the one seeded fact in a group, whole;
- every filter keeps the seeded fact for a matching value and drops it for another, with values sent as text;
- a split comparison keeps the unsplit headline, running the services and the catalog's hooks.

It does not check today's live data where a product serves today differently, filtered sums, or
parity with the product's own dashboard.

## Development

```sh
bundle install
bundle exec rake test
```
