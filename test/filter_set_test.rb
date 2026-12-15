# frozen_string_literal: true

require "test_helper"

class FilterSetTest < Minitest::Test
  include FakeProductTest

  def filter_set(key) = PostcoAnalytics::FilterSet.new(shop: shop, metric: metric(key))

  def test_accepts_an_empty_filter_set
    assert_equal({}, filter_set("fake.orders").validate!({}))
  end

  def test_returns_string_keys_and_normalised_values
    assert_equal({ "country" => ["MY"] }, filter_set("fake.orders").validate!(country: ["my"]))
  end

  def test_accepts_several_filters_at_once
    assert_equal(
      { "country" => ["MY"], "status" => ["completed"] },
      filter_set("fake.orders").validate!(country: ["MY"], status: ["Completed"]),
    )
  end

  def test_refuses_a_filter_the_metric_does_not_declare
    error = assert_raises(PostcoAnalytics::FilterNotAllowedError) { filter_set("fake.revenue").validate!(status: ["completed"]) }

    assert_equal("Metric 'fake.revenue' does not accept the filter 'status'. Accepted filters are country.", error.message)
  end

  def test_refuses_a_filter_given_no_values
    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { filter_set("fake.orders").validate!(country: []) }

    assert_equal("Filter 'country' was given no values.", error.message)
  end

  def test_refuses_more_values_than_the_per_key_limit
    values = Array.new(PostcoAnalytics::Limits::MAX_FILTER_VALUES_PER_KEY + 1) { "MY" }

    error = assert_raises(PostcoAnalytics::InvalidArgumentError) { filter_set("fake.orders").validate!(country: values) }
    assert_equal("Filter 'country' has 21 values. Maximum is 20 per key.", error.message)
  end

  def test_refuses_a_value_the_vocabulary_does_not_recognise
    error = assert_raises(PostcoAnalytics::FilterNotAllowedError) { filter_set("fake.orders").validate!(country: ["Malaysia"]) }

    assert_match(/ISO 3166-1 alpha-2/, error.message)
  end

  def test_names_none_when_a_metric_accepts_no_filters
    error = assert_raises(PostcoAnalytics::FilterNotAllowedError) { filter_set("fake.return_rate").validate!(country: ["MY"]) }

    assert_match(/Accepted filters are none/, error.message)
  end

  class SilentVocabulary < FakeProduct::Vocabulary
    def validate!(*) = nil
  end

  def test_refuses_a_vocabulary_that_returns_no_values
    catalog = FakeProduct.catalog(filter_vocabulary: SilentVocabulary)
    filter_set = PostcoAnalytics::FilterSet.new(shop: shop, metric: catalog.fetch("fake.orders"))

    error = assert_raises(ArgumentError) { filter_set.validate!("country" => ["MY"]) }
    assert_match(/must return the accepted values of filter 'country' as a non-empty Array; it returned nil/, error.message)
  end
end
