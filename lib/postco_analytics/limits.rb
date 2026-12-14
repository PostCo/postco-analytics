# frozen_string_literal: true

module PostcoAnalytics
  module Limits
    MAX_RANGE_DAYS = 400
    MAX_SERIES_POINTS = 500
    MAX_BREAKDOWN_GROUPS = 100
    MAX_RESPONSE_BYTES = 256 * 1024
    MAX_EXECUTION_SECONDS = 10
    MAX_FILTER_VALUES_PER_KEY = 20
    GRAINS = ["total", "day", "week", "month"].freeze
  end
end
