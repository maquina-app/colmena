# frozen_string_literal: true

require_relative "lib/colmena/runtime/version"

Gem::Specification.new do |spec|
  spec.name = "colmena-runtime"
  spec.version = Colmena::Runtime::VERSION
  spec.authors = ["Colmena"]
  spec.summary = "The worker that runs a Nexo package for Colmena, plus the helpers package code uses"
  spec.license = "MIT"
  spec.required_ruby_version = [">= 4.0", "< 4.2"]

  spec.files = Dir["lib/**/*.rb", "exe/*"]
  spec.bindir = "exe"
  spec.executables = ["colmena-worker"]
  spec.require_paths = ["lib"]

  spec.add_dependency "nexo_ai", "~> 0.17"
  spec.add_dependency "ruby_llm", "~> 2.2"
end
