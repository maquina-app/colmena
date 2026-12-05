# frozen_string_literal: true

require_relative "lib/nexo_pack/version"

Gem::Specification.new do |spec|
  spec.name = "nexo_pack"
  spec.version = NexoPack::VERSION
  spec.authors = ["Colmena"]
  spec.summary = "Scaffold, lint, test, pack and push .nexo packages for Colmena"
  spec.license = "MIT"
  spec.required_ruby_version = [">= 4.0", "< 4.2"]

  spec.files = Dir["lib/**/*.rb", "exe/*", "schema/*.json", "templates/**/*", "templates/**/.*", "README.md"]
  spec.bindir = "exe"
  spec.executables = ["nexo-pack"]
  spec.require_paths = ["lib"]

  spec.add_dependency "prism", "~> 2.1"
  spec.add_dependency "rubocop", "~> 1.91"
  spec.add_dependency "json_schemer", "~> 2.5"
  spec.add_dependency "herb", "~> 0.11"
  spec.add_dependency "zstd-ruby", "~> 2.0"
end
