# frozen_string_literal: true

# Scaffolds, lints, tests, packs and pushes `.nexo` packages. Every check is
# static: package code is read and parsed, never loaded or evaluated.
module NexoPack
  ROOT = File.expand_path("..", __dir__)
end

require_relative "nexo_pack/version"
require_relative "nexo_pack/limits"
require_relative "nexo_pack/finding"
require_relative "nexo_pack/tree"
require_relative "nexo_pack/manifest"
require_relative "nexo_pack/facts"
require_relative "nexo_pack/stages/tree"
require_relative "nexo_pack/stages/manifest"
require_relative "nexo_pack/stages/facts"
require_relative "nexo_pack/stages/cops"
require_relative "nexo_pack/lint"
require_relative "nexo_pack/report"
require_relative "nexo_pack/pack"
require_relative "nexo_pack/archive"
require_relative "nexo_pack/push"
require_relative "nexo_pack/cli"
