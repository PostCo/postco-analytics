# frozen_string_literal: true

module PostcoAnalytics
  # A count or an amount of money with the number of rows behind it, so a total that really is 0 is
  # told apart from a period no rows matched. A reader returns it in place of an Integer.
  Sum = Data.define(:amount, :rows) do
    def self.zero = new(amount: 0, rows: 0)

    # SQL's SUM over nothing is NULL.
    def initialize(amount:, rows:)
      super(amount: amount || 0, rows: rows)
    end

    # Only another Sum: a plain amount has no row count to add.
    def +(other)
      raise TypeError, "cannot add #{other.inspect} to a PostcoAnalytics::Sum" unless other.is_a?(Sum)

      Sum.new(amount: amount + other.amount, rows: rows + other.rows)
    end

    def empty? = rows.zero? && amount.zero?
  end
end
