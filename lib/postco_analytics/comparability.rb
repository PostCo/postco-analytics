# frozen_string_literal: true

module PostcoAnalytics
  # Builds `comparability_note`. Present and null when the comparison is clean.
  class Comparability
    # @param data_start_name [String] what `first_date` is, as in "this retailer's first return"
    def initialize(period_a:, period_b:, today:, first_date: nil, data_start_name: nil)
      @period_a = period_a
      @period_b = period_b
      @today = today
      @first_date = first_date
      @data_start_name = data_start_name
    end

    # @return [String, nil]
    def note
      notes = [
        unequal_length_note,
        incomplete_note(@period_a, "A"),
        incomplete_note(@period_b, "B"),
        onboarding_note,
      ].compact

      notes.presence&.join(" ")
    end

    private

    def unequal_length_note
      return if @period_a.days == @period_b.days

      "The periods are of unequal length: A covers #{pluralize_days(@period_a.days)}, " \
        "B covers #{pluralize_days(@period_b.days)}."
    end

    def incomplete_note(period, label)
      return if period.end_date < @today

      elapsed = (@today - period.start_date).to_i + 1
      expected = expected_days(period)

      if expected && expected > elapsed
        "Period #{label} is incomplete: #{elapsed} of #{expected} days have elapsed."
      else
        "Period #{label} runs to today and may be incomplete."
      end
    end

    def expected_days(period)
      case period.relative_range
      when "this_month" then period.start_date.end_of_month.day
      when "this_quarter" then (period.start_date.end_of_quarter - period.start_date).to_i + 1
      when "this_year" then (period.start_date.end_of_year - period.start_date).to_i + 1
      end
    end

    def onboarding_note
      return if @first_date.nil?

      early = [@period_a, @period_b].select { |period| period.start_date < @first_date }
      return if early.empty?

      labels = early.map { |period| period.equal?(@period_a) ? "A" : "B" }

      "Period #{labels.join(" and ")} #{labels.size > 1 ? "start" : "starts"} before this retailer's " \
        "#{@data_start_name} on #{@first_date}, so #{labels.size > 1 ? "they cover" : "it covers"} " \
        "time with no data."
    end

    def pluralize_days(days)
      "#{days} #{"day".pluralize(days)}"
    end
  end
end
