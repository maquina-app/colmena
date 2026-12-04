# frozen_string_literal: true

module NexoPack
  # The platform's package limits. Colmena's upload route and intake reuse
  # these constants, so an author's `nexo-pack lint` and the server agree.
  module Limits
    PACKED_BYTES = 25 * 1024**2
    UNPACKED_BYTES = 100 * 1024**2
    MAX_FILES = 2_000
    MAX_PATH_BYTES = 255
    RUBY = Gem::Requirement.new(">= 4.0", "< 4.2")
  end
end
