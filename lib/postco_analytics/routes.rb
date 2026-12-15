# frozen_string_literal: true

module PostcoAnalytics
  # Draws the five endpoints inside the product's routes, pointing at its controller.
  #
  #   namespace :mcp do # serves Mcp::AnalyticsController at /mcp/analytics/...
  #     scope("analytics", as: "analytics") { PostcoAnalytics::Routes.draw(self, controller: "analytics") }
  #   end
  #
  # A `namespace :analytics` there would look for Mcp::Analytics::AnalyticsController.
  module Routes
    module_function

    def draw(router, controller:)
      router.get("metrics", to: "#{controller}#list_metrics")
      # Keys carry a dot (`returns.refund_amount`); format: false stops Rails reading it as a format.
      router.get(
        "metrics/:key",
        to: "#{controller}#describe_metric",
        constraints: { key: /[a-z0-9_.]+/ },
        format: false,
      )
      router.post("query", to: "#{controller}#query_metric")
      router.post("breakdown", to: "#{controller}#breakdown_metric")
      router.post("compare", to: "#{controller}#compare_periods")
    end
  end
end
