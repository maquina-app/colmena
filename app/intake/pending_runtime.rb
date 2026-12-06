# frozen_string_literal: true

module Intake
  # The installer and reflector until the agent runtime ships (spec 06): every call answers
  # :pending, so install and reflect wait and the verdict is at most needs_review.
  class PendingRuntime
    def call(_version) = :pending
  end
end
