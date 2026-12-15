# frozen_string_literal: true

require_relative "lib/postco_analytics/version"

Gem::Specification.new do |spec|
  spec.name = "postco_analytics"
  spec.version = PostcoAnalytics::VERSION
  spec.authors = ["PostCo"]
  spec.summary = "The analytics API every PostCo product serves: metrics, readers, and their endpoints."
  spec.homepage = "https://github.com/PostCo/postco-analytics"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata["allowed_push_host"] = "https://not-published.invalid"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "actionpack", ">= 7.2", "< 9"
  spec.add_dependency "activesupport", ">= 7.2", "< 9"
  spec.add_dependency "money", ">= 6.19", "< 8"
end
