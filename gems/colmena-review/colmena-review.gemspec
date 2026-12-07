# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "colmena-review"
  spec.version = "0.1.0"
  spec.authors = ["Colmena"]
  spec.summary = "The opt-in LLM review of an uploaded Nexo package against its stated intent"
  spec.license = "MIT"
  spec.required_ruby_version = [">= 4.0", "< 4.2"]

  spec.files = Dir["lib/**/*.rb"]
  spec.require_paths = ["lib"]

  spec.add_dependency "colmena-runtime"
  spec.add_dependency "nexo_ai", "~> 0.17"
  spec.add_dependency "ruby_llm", "2.2.3"
end
