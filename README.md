# postco_analytics

The analytics API every PostCo product serves to the MCP Worker: list, describe, query, break down
and compare metrics. Extracted from Tapir's `Analytics::Internal`; answers, messages and error codes
are Tapir's.

A product writes two things: readers that return its numbers, and a catalog that lists its metrics.
The gem owns dates, validation, ranking, change math, value encoding, the envelope and the endpoints.

## Install

```ruby
# Gemfile
gem "postco_analytics", git: "https://github.com/PostCo/postco-analytics.git", tag: "v0.2.1"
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
| `breakdown(dimension:)` | `[{ label => figure }, { label => { name: ... } }]`: the groups, and attributes shown beside each group, in a breakdown and in a split comparison (keys matched as text; they may not be `group`, `value`, `formatted`, `currency`, `exponent`, `period_a`, `period_b`, `absolute_change`, `relative_change` or `relative_change_formatted`). A comparison shows the later period's, so use them to describe the group, not the period |

A figure is one of:

| Unit | Figure |
|---|---|
| `count` | Integer, or a `PostcoAnalytics::Sum` |
| `minor_currency_units` | Integer in cents, never a `Money` object or a Float; or a `PostcoAnalytics::Sum` |
| `minor_currency_units`, an average | `PostcoAnalytics::Fraction.new(numerator: cents, denominator: count)` |
| `average` | `PostcoAnalytics::Fraction.new(numerator: sum, denominator: count)`, shown to one decimal (`4.4`) |
| `ratio` | `PostcoAnalytics::Fraction.new(numerator: part, denominator: whole)` |

The gem divides a Fraction once, at the end, per total, bucket and group: an average amount of money
into whole cents (half to even), an `average` into tenths (half up, `exponent: 1`), a ratio into
ten-thousandths (`exponent: 4`). Return the parts, never a divided figure, so weeks, months and
totals divide the sums. A ratio cannot offer `compare`. An `average` can: the change is between the
two figures as shown, and is null when either period has no rows. A period, bucket or group with no
rows has no average, so its `value` and `formatted` are null; an average amount of money or a ratio
shows 0 there.

A plain 0 is reported as no data. Where a figure can be 0 although rows matched, such as amounts that
cancel out, return the row count with it, and only a period without rows is reported as empty:

```ruby
COLUMNS = [Arel.sql("SUM(impact_cents)"), Arel.sql("COUNT(impact_cents)")].freeze

def total = figure(*scope.pick(*COLUMNS))
def daily = scope.group(:local_date).pluck(:local_date, *COLUMNS).to_h { |date, *parts| [date, figure(*parts)] }
def figure(cents, rows) = PostcoAnalytics::Sum.new(amount: cents, rows: rows)
```

Count the rows that have an amount, so `COUNT(column)` where the column can be NULL, and leave rows without one
out of `breakdown`. The contract kit can't check that. Use a `Sum` for every
day of `daily`, or for none: a `Sum` refuses to be added to a plain number. Ruby's `sum` starts from 0, so
add sources with `.sum(PostcoAnalytics::Sum.zero)`.

Inside a reader: `shop`, `metric`, `time_range` (`start_date`, `end_date`, `time_zone`),
`period_range` (the range as zoned times), `filters` and `filter_values(key)` (the validated
values), `options` (from `.with(...)`), and `apply_filters(scope)`, which runs each declared
filter's `apply` on the reader. A reader that takes filters another way can read `filter_values`
and skip `apply_filters`. Declare extra `.with` options by overriding `self.validate_options!`.

When a shop's data can't answer yet, raise `PostcoAnalytics::DataNotReadyError` with what is wrong and
what to do ("Sales need the store's orders connected. Connect them in Settings."). It answers 409
`data_not_ready`. Use it for a source that isn't connected, is still syncing, or hasn't reached the
period asked for; never return 0 for those.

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

A metric may also set:

| Key | Meaning |
|---|---|
| `time_basis: "offered_at"` | the timestamp this metric is dated by, when it differs from the catalog's |
| `all_time: true` | it answers `relative_range: "all_time"`, from the catalog's `data_start` to today, with no 400-day limit. Not in `compare`. Give the catalog a `statement_timeout`: nothing else bounds the read |
| `point_in_time: true` | a figure for right now, such as points held. It answers today only. Grains must be `["total"]`, with no `:compare` |

`describe_metric` and `list_metrics` show `all_time` and `point_in_time` only on metrics that set them.

| Hook | Called as | Returns |
|---|---|---|
| `time_zone:` | `(shop)` | IANA zone name, such as `"Asia/Kuala_Lumpur"` |
| `time_basis:` | `(shop)` | the name of the timestamp figures are dated by, unless a metric names its own |
| `currency:` | `(shop)` | ISO code; needed by money metrics |
| `currency_eras:` | `(shop, time_zone:, period:)` | a `PostcoAnalytics::CurrencyEras`; optional, defaults to the shop's one currency for all time |
| `data_start:` | `(shop, time_zone:)` | the first date the shop has data, or nil; with `data_start_name:` ("first order"). It must be the earliest date **any** metric can count, or `all_time` leaves facts out. Setting it also makes earlier ranges answer `range_before_onboarding`, and adds a note to comparisons that start before it |
| `filter_vocabulary:` | a class: `KINDS`, `.new(shop:)`, `#validate!(kind, key, values)` | the accepted values, normalised, as a non-empty Array; raise `PostcoAnalytics::FilterNotAllowedError` for a bad one. Values arrive as text |
| `freshness:` | `{ basis => ->(shop) { ... } }` | `{ max_staleness_seconds:, next_refresh_at: }` for each reader's `FRESHNESS_BASIS`. A listing calls it once per metric, so cache its lookup, and it must answer for every shop, one that has never synced included |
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

Inside another namespace, draw the routes in a `scope`:

```ruby
namespace :mcp do # serves Mcp::AnalyticsController at /mcp/analytics/...
  scope("analytics", as: "analytics") { PostcoAnalytics::Routes.draw(self, controller: "analytics") }
end
```

A `namespace :analytics` there would look for `Mcp::Analytics::AnalyticsController`.

Under `postco_mcp_resource`, each refusal is audited with its own code. Include
`PostcoMcpResource::Controller` first (normally in the base controller), then this concern; the other
way round, every refusal answers 500. The gem hands the refusal over in `@mcp_error`, which
`postco_mcp_resource` v0.2.0 reads.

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

  # Optional: one fact with no value for the dimension. nil where it always has one.
  def reader_contract_seed_blank(metric, dimension, shop, at:)
    create(:order, shop: shop, placed_at: at, total_cents: 1_500, country_code: nil)
    metric.money? ? 1_500 : 1
  end

  # Optional: facts whose figure is 0, such as amounts that cancel out. nil where it can't be 0 with rows.
  def reader_contract_seed_zero(metric, shop, at:)
    return unless metric.money?

    [1_500, -1_500].each { |cents| create(:order, shop: shop, placed_at: at, total_cents: cents) }
    RollupJob.perform_now(shop, at.to_date)
    0
  end
end
```

For every metric it checks that:
- the total is exactly the seeded fact, with another shop's fact present;
- days are cut at the shop's local midnight, in the total and in the day series;
- where clocks go back at midnight, a fact in the repeated hour counts on its own day only;
- a month bucket equals the total over the same days, so an average is not added up day by day;
- an additive metric's series adds up to its total;
- every dimension puts the one seeded fact in a group, whole;
- every filter keeps the seeded fact for a matching value and drops it for another, with values sent as text;
- a split comparison keeps the unsplit headline, running the services and the catalog's hooks;
- an `all_time` metric's first fact is not before the catalog's `data_start`;
- a fact with a blank dimension is in no group and still in the headline (with `reader_contract_seed_blank`);
- rows that add up to 0 are not reported as no data, and a range without rows is (with `reader_contract_seed_zero`).

A `point_in_time` metric is seeded now and read today, and skips the checks on days, series and months.

It does not check today's live data where a product serves today differently, filtered sums, or
parity with the product's own dashboard.

## Endpoint contract

Checks the product's real endpoints refuse every argument of the wrong JSON type with 400, not 500.

```ruby
class AnalyticsEndpointContractTest < ActionDispatch::IntegrationTest
  include PostcoAnalytics::EndpointContract

  def analytics_contract_catalog = CATALOG
  def analytics_contract_path = "/internal/v1/mcp/analytics"
  def analytics_contract_headers = { "Authorization" => "Bearer #{token}" } # may read every metric
end
```

## Development

```sh
bundle install
bundle exec rake test
```
