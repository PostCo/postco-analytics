# frozen_string_literal: true

module PostcoAnalytics
  # The Worker reads `error.code` from the body and hands it, with `message`, to the model.
  class Error < StandardError
    attr_reader :error_code, :http_status, :correlation_id

    def initialize(message, error_code:, http_status: :bad_request, correlation_id: nil)
      super(message)
      @error_code = error_code
      @http_status = http_status
      @correlation_id = correlation_id
    end

    def as_json(*)
      {
        error: {
          code: error_code,
          message: message,
          correlation_id: correlation_id,
        }.compact,
      }
    end
  end

  class InvalidArgumentError < Error
    def initialize(message)
      super(message, error_code: "invalid_argument")
    end
  end

  class UnknownMetricError < Error
    def initialize(message)
      super(message, error_code: "unknown_metric", http_status: :not_found)
    end
  end

  # For a product's authorize_analytics_metric!: the caller may not read this metric.
  class InsufficientScopeError < Error
    def initialize(message)
      super(message, error_code: "insufficient_scope", http_status: :forbidden)
    end
  end

  class FilterNotAllowedError < Error
    def initialize(message)
      super(message, error_code: "filter_not_allowed")
    end
  end

  class DimensionNotAllowedError < Error
    def initialize(message)
      super(message, error_code: "dimension_not_allowed")
    end
  end

  class GrainNotSupportedError < Error
    def initialize(message)
      super(message, error_code: "grain_not_supported")
    end
  end

  class RangeTooLargeError < Error
    def initialize(message)
      super(message, error_code: "range_too_large")
    end
  end

  class MixedCurrencyRangeError < Error
    def initialize(message)
      super(message, error_code: "mixed_currency_range")
    end
  end

  class TimeoutError < Error
    def initialize(message)
      super(message, error_code: "timeout", http_status: :gateway_timeout)
    end
  end

  class ResponseTooLargeError < Error
    def initialize(message)
      super(message, error_code: "response_too_large", http_status: :payload_too_large)
    end
  end

  # For a reader: this shop's data can't answer yet, such as a source that isn't connected or is
  # still syncing. The message says which, and what to do.
  class DataNotReadyError < Error
    def initialize(message)
      super(message, error_code: "data_not_ready", http_status: :conflict)
    end
  end

  # Raised by a catalog's statement_timeout hook when the database cancels a query.
  class QueryCanceled < StandardError; end
end
