# frozen_string_literal: true

require "colmena/worker"
require_relative "review/output"
require_relative "review/workflow"
require_relative "review/service"

module Colmena
  # The opt-in LLM review at intake: a Nexo workflow that reads a package's manifest, intent, file
  # list and tool sources and answers findings about where the code and the intent disagree. It
  # runs only in `colmena-worker --review`, started by the host's Intake::LlmReviewer; its findings
  # can only warn (the host clamps them to medium).
  module Review
  end
end
