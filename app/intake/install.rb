# frozen_string_literal: true

module Intake
  # The install step: asks the installer to bundle the package's Gemfile.lock. Answers the step
  # state ("ok", "wait" while the runtime is pending, "fail") and the findings to record.
  class Install
    def initialize(installer)
      @installer = installer
    end

    def call(version)
      result = @installer.call(version)
      case result
      when :pending then ["wait", []]
      when :ok, true then ["ok", []]
      else ["fail", [{"stage" => "s4", "category" => "install_failed", "severity" => "high", "path" => "Gemfile.lock",
                      "message" => "Bundler could not install the package's Gemfile.lock"}]]
      end
    end
  end
end
