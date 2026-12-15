# frozen_string_literal: true

require "active_support/json"

module PostcoAnalytics
  # Checks a product runs against its real figure endpoints: an argument of the wrong JSON type is
  # refused with 400 invalid_argument, never a 500. Include it in an integration test and define:
  #
  #   analytics_contract_catalog -> the product's Catalog
  #   analytics_contract_path    -> the path the five endpoints are under, such as
  #       "/internal/v1/mcp/analytics"
  #   analytics_contract_headers -> headers that authenticate a caller who may read every metric
  module EndpointContract
    PERIOD = { "start_date" => "2026-06-01", "end_date" => "2026-06-07" }.freeze
    EARLIER = { "start_date" => "2026-05-01", "end_date" => "2026-05-07" }.freeze

    NOT_TEXT = [7, true, ["x"], { "x" => 1 }].freeze
    NOT_AN_OBJECT = ["x", 7, true, ["x"]].freeze
    WRONG_TYPES = {
      "metric" => NOT_TEXT,
      "relative_range" => NOT_TEXT,
      "start_date" => NOT_TEXT,
      "end_date" => NOT_TEXT,
      "grain" => NOT_TEXT,
      "dimension" => NOT_TEXT,
      "limit" => [true, ["x"], { "x" => 1 }].freeze,
      "filters" => (NOT_AN_OBJECT + [{ "x" => { "y" => 1 } }, { "x" => [["y"]] }]).freeze,
      "period_a" => (NOT_AN_OBJECT + NOT_TEXT.map { |value| { "start_date" => value, "end_date" => "2026-05-07" } }).freeze,
      "period_b" => (NOT_AN_OBJECT + NOT_TEXT.map { |value| { "relative_range" => value } }).freeze,
    }.freeze
    ARGUMENTS = {
      query: ["metric", "relative_range", "start_date", "end_date", "grain", "filters"],
      breakdown: ["metric", "relative_range", "start_date", "end_date", "dimension", "limit", "filters"],
      compare: ["metric", "period_a", "period_b", "dimension", "limit", "filters"],
    }.freeze

    def test_analytics_contract_lists_the_metrics
      get("#{analytics_contract_path}/metrics", headers: analytics_contract_headers)

      assert_equal(200, response.status, "the listing did not answer: #{response.body}")
    end

    ARGUMENTS.each do |operation, arguments|
      define_method(:"test_analytics_contract_#{operation}_refuses_arguments_of_the_wrong_type") do
        metric = analytics_contract_catalog.all.find { |candidate| candidate.supports?(operation) }
        skip("no metric offers #{operation}") if metric.nil?

        arguments.each do |name|
          WRONG_TYPES.fetch(name).each do |value|
            assert_analytics_argument_refused(operation, contract_arguments(operation, metric, name).merge(name => value), name)
          end
        end
      end
    end

    private

    # Everything else is valid, so only the argument under test can be what is refused.
    def contract_arguments(operation, metric, name)
      valid = { "metric" => metric.key }
      return valid.merge("period_a" => EARLIER, "period_b" => PERIOD) if operation == :compare

      valid.merge!(PERIOD) unless name == "relative_range"
      valid["dimension"] = metric.dimensions.first if operation == :breakdown
      valid
    end

    def assert_analytics_argument_refused(operation, arguments, name)
      post(
        "#{analytics_contract_path}/#{operation}",
        params: arguments.to_json,
        headers: analytics_contract_headers.merge("CONTENT_TYPE" => "application/json"),
      )
      sent = "#{operation} with #{name} #{arguments[name].to_json}"
      error = ActiveSupport::JSON.decode(response.body)["error"] || {}

      assert_equal([400, "invalid_argument"], [response.status, error["code"]], "#{sent}: #{response.body}")
      assert_includes(error["message"], name, "#{sent}: the message does not name the argument")
    end
  end
end
