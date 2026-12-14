# frozen_string_literal: true

module PostcoAnalytics
  # How current a metric's answer can be. A product reading a periodically refreshed source
  # registers that basis on its catalog with its own staleness.
  module Freshness
    LIVE = "live"
    LIVE_STALENESS = { max_staleness_seconds: 0, next_refresh_at: nil }.freeze
  end
end
