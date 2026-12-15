# Changelog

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
- Negative money puts the minus sign first in every currency, whatever the app's Money settings.
- An argument of the wrong JSON type answers 400 `invalid_argument` and names the type expected. Most
  answered 500. A `metric` that isn't a string was 404 `unknown_metric`, a `dimension` was
  `dimension_not_allowed`, and a list or object inside a filter was `filter_not_allowed`. A period sent as
  a list of pairs used to be accepted.
- Under `postco_mcp_resource`, a refusal is audited with its own code instead of `success`.
- The refusal for an unknown `relative_range` names `today` and `all_time` too.

### Added

- Unit `average`, shown to one decimal, which may be compared.
- Metric keys `all_time: true`, `point_in_time: true` and `time_basis:`.
- Relative ranges `today` and `all_time`. The MCP Worker must add them to its list before an AI can send
  them. `TimeRange::RELATIVE_RANGES` is unchanged.
- `DataNotReadyError`: 409 `data_not_ready`.
- `PostcoAnalytics::EndpointContract`, and the optional `reader_contract_seed_blank` in `ReaderContract`.
