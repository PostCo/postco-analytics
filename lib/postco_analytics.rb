# frozen_string_literal: true

require "active_support"
require "active_support/core_ext"
require "money"

require_relative "postco_analytics/version"
require_relative "postco_analytics/errors"
require_relative "postco_analytics/limits"
require_relative "postco_analytics/freshness"
require_relative "postco_analytics/fraction"
require_relative "postco_analytics/value"
require_relative "postco_analytics/time_range"
require_relative "postco_analytics/rollup"
require_relative "postco_analytics/currency_eras"
require_relative "postco_analytics/filter"
require_relative "postco_analytics/reader"
require_relative "postco_analytics/metric"
require_relative "postco_analytics/catalog"
require_relative "postco_analytics/filter_set"
require_relative "postco_analytics/data_window"
require_relative "postco_analytics/comparability"
require_relative "postco_analytics/envelope"
require_relative "postco_analytics/metric_query"
require_relative "postco_analytics/query_service"
require_relative "postco_analytics/breakdown_service"
require_relative "postco_analytics/comparison_service"

module PostcoAnalytics
  autoload :Controller, "postco_analytics/controller"
  autoload :Routes, "postco_analytics/routes"
  autoload :EndpointContract, "postco_analytics/endpoint_contract"
  autoload :ReaderContract, "postco_analytics/reader_contract"
end
