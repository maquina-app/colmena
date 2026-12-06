# frozen_string_literal: true

module Colmena
  module Runtime
    VERSION = "0.1.0"
    # What the worker runs on: checked at boot (exit 78 otherwise).
    RUBY_REQUIREMENT = [">= 4.0", "< 4.2"].freeze
    NEXO_REQUIREMENT = "~> 0.17"
  end
end
