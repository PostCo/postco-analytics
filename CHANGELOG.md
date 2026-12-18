# Changelog

## 0.2.2

### Fixed

- Negative counts and averages now display correctly in totals and groups. For example, a drop of 240
  displays as `-240` instead of `-,240`. Numeric values are unchanged.
- Nothing else changes. Counts that are 0 or more, amounts of money and ratios read as before.

### Upgrading

- `~> 0.2.0` accepts this version. An app that shows these figures moves its Gemfile tag to `v0.2.2`.

## 0.2.1

### Answers that change

- A split comparison shows each group's attributes, such as `name`, beside its figures, as a breakdown does. A
  group in both periods shows the later period's. Every reader that already gives attributes gets this.
- A reader's attributes may no longer be named `period_a`, `period_b`, `absolute_change`, `relative_change` or
  `relative_change_formatted`.
- Where clocks change at midnight, such as Santiago, Cairo, Beirut and Nuuk, a period that ends on that day now
  ends with the day. It used to leave out the hour that repeats, or run on into the next day.

Nothing else changes until a reader returns a `Sum`.

### Added

- `PostcoAnalytics::Sum.new(amount:, rows:)`, which a reader may return in place of an Integer. A total,
  series or comparison that is 0 although rows matched then has no `empty_reason`; with no rows it
  keeps the one it had.
- The optional `reader_contract_seed_zero` in `ReaderContract`. Without it, the new check is skipped.
- `ReaderContract` checks that a fact in the hour repeated at midnight counts on its own day only. Every app's
  kit runs it.

### Upgrading

- `~> 0.2.0` accepts this version. An engine that returns a `Sum` pins `~> 0.2.1`, and the app it is mounted in
  moves its Gemfile tag to `v0.2.1` before or with that engine's release.

## 0.2.0

### Upgrading from 0.1.0

- Pin the tag `v0.2.0` in the Gemfile and `~> 0.2.0` in an engine's gemspec. An app and the engines it
  mounts share one version, so they move together.
- **Breaking:** `freshness:` hooks take the shop: `->(shop) { ... }`. So do `Metric#freshness(shop)` and
  `Catalog#staleness(basis, shop)`. A hook that doesn't take it stops the boot.
- Delete any `render_analytics_error` override that sets `@mcp_error`.
- `Money.default_formatting_rules = { sign_before_symbol: true }` is no longer needed for the gem.

### Answers that change

- `relative_change` divides by the size of the earlier figure, so a rise from a negative figure is
  positive. Only a negative earlier figure answers differently.
- A split comparison no longer says `no_data` when its rows all have a blank value for the dimension.
- A split comparison reads every group of both periods before it keeps the largest. With over 100 groups,
  one outside a period's top 100 used to show 0 for that period, and `truncated` could be false.
- Negative money puts the minus sign first in every currency, whatever the app's Money settings.
- An argument of the wrong JSON type answers 400 `invalid_argument` and names the type expected. Most
  answered 500. A `metric` that isn't a string was 404 `unknown_metric`, a `dimension` was
  `dimension_not_allowed`, and a list or object inside a filter was `filter_not_allowed`. A period sent as
  a list of pairs used to be accepted.
- Under `postco_mcp_resource`, a refusal is audited with its own code instead of `success`.
- The refusal for an unknown `relative_range` names `today` and `all_time` too.

### Added

- Unit `average`, shown to one decimal, which may be compared. With no rows its `value` and `formatted`
  are null.
- Metric keys `all_time: true`, `point_in_time: true` and `time_basis:`.
- Relative ranges `today` and `all_time`. `TimeRange::RELATIVE_RANGES` is unchanged.
- `DataNotReadyError`: 409 `data_not_ready`.
- `PostcoAnalytics::EndpointContract`, and the optional `reader_contract_seed_blank` in `ReaderContract`.
