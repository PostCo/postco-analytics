# frozen_string_literal: true

require "action_controller"

module PostcoAnalytics
  # The five analytics endpoints, for a product's controller to include. The product's controller
  # authenticates first and defines:
  #
  #   analytics_catalog                  -> the product's Catalog
  #   analytics_shop                     -> the shop the credential names
  #   correlation_id                     -> the request's correlation id
  #   authorize_analytics_metric!(metric) -> raise when this caller may not read the metric
  #   analytics_metric_listed?(metric)    -> whether list_metrics shows it to this caller
  module Controller
    extend ActiveSupport::Concern

    PERIOD_KEYS = ["relative_range", "start_date", "end_date"].freeze

    included do
      # Rails would wrap a JSON body under a key named after the controller, which breaks the
      # unknown-argument check.
      wrap_parameters(false)

      rescue_from PostcoAnalytics::Error, with: :render_analytics_error
      rescue_from ActionController::ParameterMissing, with: :render_analytics_parameter_missing
    end

    # GET metrics
    def list_metrics
      reject_unknown_arguments("class")

      metrics = analytics_catalog.by_class(text_argument(:class)).select { |metric| analytics_metric_listed?(metric) }

      render_analytics(
        data: { metrics: metrics.map { |metric| metric.to_summary(shop: analytics_shop) } },
        meta: {
          definition_version: analytics_catalog.definition_version,
          row_count: metrics.size,
          as_of: Time.current.utc.iso8601,
          correlation_id: correlation_id,
        },
      )
    end

    # GET metrics/:key
    def describe_metric
      reject_unknown_arguments

      metric = analytics_catalog.fetch(params[:key])
      authorize_analytics_metric!(metric)

      render_analytics(
        data: metric.to_description(shop: analytics_shop),
        meta: {
          definition_version: analytics_catalog.definition_version,
          row_count: 1,
          as_of: Time.current.utc.iso8601,
          correlation_id: correlation_id,
        },
      )
    end

    # POST query
    def query_metric
      reject_unknown_arguments(["metric", "relative_range", "start_date", "end_date", "grain", "filters"])

      metric = resolved_metric
      render_analytics(
        QueryService.new(
          shop: analytics_shop,
          metric: metric,
          time_range: resolved_time_range(params, metric),
          grain: text_argument(:grain),
          filters: permitted_filters,
          correlation_id: correlation_id,
        ).call,
      )
    end

    # POST breakdown
    def breakdown_metric
      reject_unknown_arguments(["metric", "relative_range", "start_date", "end_date", "dimension", "limit", "filters"])

      metric = resolved_metric
      render_analytics(
        BreakdownService.new(
          shop: analytics_shop,
          metric: metric,
          time_range: resolved_time_range(params, metric),
          dimension: text_argument(:dimension) || params.require(:dimension),
          limit: limit_argument,
          filters: permitted_filters,
          correlation_id: correlation_id,
        ).call,
      )
    end

    # POST compare
    def compare_periods
      reject_unknown_arguments(["metric", "period_a", "period_b", "dimension", "limit", "filters"])

      render_analytics(
        ComparisonService.new(
          shop: analytics_shop,
          metric: resolved_metric,
          period_a: resolved_period(:period_a),
          period_b: resolved_period(:period_b),
          dimension: text_argument(:dimension),
          limit: limit_argument,
          filters: permitted_filters,
          correlation_id: correlation_id,
        ).call,
      )
    end

    private

    def render_analytics(payload)
      body = payload.to_json

      if body.bytesize > Limits::MAX_RESPONSE_BYTES
        actual = ActiveSupport::NumberHelper.number_to_human_size(body.bytesize)
        cap = ActiveSupport::NumberHelper.number_to_human_size(Limits::MAX_RESPONSE_BYTES)

        raise ResponseTooLargeError,
          "Response is #{actual}. Maximum is #{cap}. Narrow the range, use a coarser grain, or lower the limit."
      end

      render(json: body)
    end

    def render_analytics_error(exception)
      hand_refusal_to_mcp_audit(exception)
      payload = exception.as_json
      payload[:error][:correlation_id] ||= correlation_id
      render(json: payload, status: exception.http_status)
    end

    # postco_mcp_resource audits @mcp_error, and reads a code only from its own error class. A
    # refusal rescued here never reaches it, so without this it would be audited as a success.
    def hand_refusal_to_mcp_audit(exception)
      return unless defined?(PostcoMcpResource::Controller) && is_a?(PostcoMcpResource::Controller)

      @mcp_error = PostcoMcpResource::Error.new(
        exception.message,
        code: exception.error_code,
        http_status: Rack::Utils.status_code(exception.http_status),
      )
    end

    def render_analytics_parameter_missing(exception)
      render_analytics_error(InvalidArgumentError.new("Missing required parameter '#{exception.param}'."))
    end

    def reject_unknown_arguments(*permitted)
      supplied = request.query_parameters.keys | request.request_parameters.keys
      unexpected = supplied - permitted.flatten.map(&:to_s)
      return if unexpected.empty?

      raise InvalidArgumentError,
        "Unknown #{"argument".pluralize(unexpected.size)} " \
          "#{unexpected.sort.join(", ")}. " \
          "This operation accepts #{permitted.flatten.sort.join(", ").presence || "no arguments"}."
    end

    def permitted_filters
      raw = params[:filters]
      return {} if raw.blank?

      unless raw.respond_to?(:to_unsafe_h) || raw.is_a?(Hash)
        raise InvalidArgumentError, "filters must be an object of filter keys to lists of values."
      end

      hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      hash.to_h do |key, values|
        values = Array.wrap(values)
        if values.any? { |value| value.is_a?(Array) || value.is_a?(Hash) }
          raise InvalidArgumentError, "filters.#{key} must be a list of strings."
        end

        [key.to_s, values.map(&:to_s)]
      end
    end

    # A blank value counts as not sent, whatever its type.
    def text_argument(name, source = params, label = name)
      value = source[name]
      return if value.blank?
      return value if value.is_a?(String)

      raise InvalidArgumentError, "#{label} must be a string, got #{json_type(value)}."
    end

    def limit_argument
      value = params[:limit]
      return if value.blank?
      return value if value.is_a?(String) || (value.is_a?(Numeric) && value.finite?)

      raise InvalidArgumentError, "limit must be a whole number, got #{json_type(value)}."
    end

    def json_type(value)
      case value
      when String then "a string"
      when Numeric then "a number"
      when true, false then "a boolean"
      when Array then "a list"
      else "an object"
      end
    end

    def resolved_metric
      analytics_catalog.fetch(text_argument(:metric) || params.require(:metric)).tap { |metric| authorize_analytics_metric!(metric) }
    end

    # @param within [Symbol, nil] the period these arguments are nested in
    def resolved_time_range(source, metric = nil, within: nil)
      relative_range, start_date, end_date = PERIOD_KEYS.map do |key|
        text_argument(key, source, [within, key].compact.join("."))
      end
      time_zone = analytics_catalog.time_zone_for(analytics_shop)

      TimeRange.resolve(
        time_zone: time_zone,
        first_date: relative_range == TimeRange::ALL_TIME ? all_time_start(metric, time_zone) : nil,
        relative_range: relative_range,
        start_date: start_date,
        end_date: end_date,
      )
    end

    # Today for a shop with no data yet, which answers as empty.
    def all_time_start(metric, time_zone)
      unless metric.all_time?
        raise InvalidArgumentError,
          "Metric '#{metric.key}' doesn't offer all_time. Pass start_date and end_date as YYYY-MM-DD."
      end

      window = DataWindow.new(shop: analytics_shop, catalog: analytics_catalog, time_zone: time_zone)
      window.first_date || window.today
    end

    def resolved_period(key)
      period = params[key]

      if period.blank?
        raise InvalidArgumentError,
          "#{key} is required. Give each period either a relative_range, or a start_date " \
            "and end_date as YYYY-MM-DD."
      end

      unless period.respond_to?(:to_unsafe_h)
        raise InvalidArgumentError,
          "#{key} must be an object with a relative_range, or a start_date and end_date, got #{json_type(period)}."
      end

      attributes = period.to_unsafe_h
      reject_unknown_period_keys(key, attributes)
      if attributes["relative_range"] == TimeRange::ALL_TIME
        raise InvalidArgumentError,
          "#{key} can't be all_time: a comparison needs two periods. Pass start_date and end_date as YYYY-MM-DD."
      end

      resolved_time_range(attributes, within: key)
    end

    # The top-level guard only sees top-level keys, so nested period arguments go here.
    def reject_unknown_period_keys(key, attributes)
      unexpected = attributes.keys - PERIOD_KEYS
      return if unexpected.empty?

      raise InvalidArgumentError,
        "Unknown #{"key".pluralize(unexpected.size)} #{unexpected.sort.join(", ")} in #{key}. " \
          "A period accepts #{PERIOD_KEYS.join(", ")}."
    end
  end
end
