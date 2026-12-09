# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "sandbox"
require_relative "installer"
require_relative "worker_reflector"
require_relative "llm_reviewer"
require_relative "reflect"
require_relative "review"

module Intake
  # Takes one package version from uploaded to its verdict, step by step: unpack, manifest and
  # code in the cell; install (Intake::Installer); reflect (the version's own worker, through
  # Intake::WorkerReflector); compare with the active version; when the instance turned it on and
  # nothing blocks yet, the LLM review (Intake::LlmReviewer), whose findings only warn. Each step's state is
  # saved in step_states and published on "package_version:<id>"; the verdict also refreshes
  # "agents". Idempotent: it starts by clearing the version's findings, steps and acknowledgement.
  # No transaction spans the cell or the reflector.
  class Pipeline
    def initialize(version, cell: Cell.new, installer: Installer.new(cell:), reflector: WorkerReflector.new,
      llm_reviewer: LlmReviewer.new, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @version = version
      @cell = cell
      @installer = installer
      @reflector = reflector
      @llm_reviewer = llm_reviewer
      @broadcaster = broadcaster
      @log = log
    end

    # Runs every step and returns the verdict status. Any error ends the version rejected with an
    # s0/internal_error finding; only its class is logged.
    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      reset
      cell_steps && install && reflect && compare && review
      finish(started)
    rescue => error
      @log.error("intake.failed", package_version_id: @version.id, error_class: error.class.name)
      step(@running, "fail") if @running
      record("stage" => "s0", "category" => "internal_error", "severity" => "high", "path" => ".", "message" => "Intake failed: #{error.class}")
      finish(started)
    end

    private

    def reset
      PackageVersion.transaction do
        @version.findings.delete_all
        WarningAcknowledgement.where(package_version_id: @version.id).delete_all
        @version.update!(status: "checking", step_states: PackageVersion::STEPS.to_h { [it, "todo"] }, reflection: nil, checked_at: nil)
      end
    end

    def cell_steps
      step("unpack", "run")
      result = @cell.call(@version.path)
      result.findings.each { record(it) }
      return stop("unpack") if result.manifest.nil? || blocking?("s0")

      step("unpack", "ok")
      step("manifest", "run")
      return stop("manifest") unless identify(result.manifest) && !blocking?("s1")

      step("manifest", "ok")
      step("code", "run")
      return stop("code") if blocking?("s2", "s3")

      step("code", "ok")
    end

    # Names the version from its manifest: its package (created on first sight), number and
    # manifest. The same number with other bytes is a conflict and the version stays unnamed,
    # unless the one holding the number was rejected, or declined and never activated: that one
    # gives it up, so a fixed package keeps its number.
    def identify(manifest)
      name = manifest["name"]
      number = manifest["version"]
      unless Package.valid_name?(name) && number.is_a?(String) && number.match?(PackageVersion::VERSION_FORMAT)
        record("stage" => "s0", "category" => "unidentified", "severity" => "high", "path" => "nexo.yml",
          "message" => "nexo.yml has no valid name or version")
        return false
      end

      package = Package.find_or_create_by!(name:)
      holder = package.versions.where(version: number).where.not(id: @version.id).first
      return conflict(number) if holder && !holder.number_releasable?

      PackageVersion.transaction do
        holder&.update!(package: nil, version: nil)
        @version.update!(package:, version: number, manifest:)
      end
      true
    rescue ActiveRecord::RecordNotUnique # the same number identified for another upload at once
      @version.reload
      conflict(number)
    end

    def conflict(number)
      record("stage" => "s0", "category" => "version_conflict", "severity" => "high", "path" => "nexo.yml",
        "message" => "#{number} already exists with different contents", "data" => {"version" => number, "key" => "version"})
      false
    end

    # A blocking finding from the installer fails the step and stops the pipeline.
    def install
      step("install", "run")
      @installer.call(@version).each { record(it) }
      return stop("install") if blocking?("s0", "s4")

      step("install", "ok")
    end

    def reflect
      step("reflect", "run")
      state, findings = Reflect.new(@reflector).call(@version)
      findings.each { record(it) }
      step("reflect", state)
      state != "fail"
    end

    def compare
      step("compare", "run")
      active = @version.package.active_version
      (Review.changes(@version, active) + Review.personal_data(@version)).each { record(it) }
      step("compare", "ok")
    end

    # The opt-in LLM review: skipped (no step at all) while the setting is off or when the findings
    # so far already reject the version. Its findings are s7 warnings at most, so the verdict can
    # only move from ready to needs_review. A review that can't run fails the step with one info
    # finding and leaves the verdict alone; only the error's class is logged.
    def review
      setting = Setting.current
      provider = setting&.llm_review_provider_config
      return true if provider.nil? || @version.findings.blocking.exists?

      step(PackageVersion::REVIEW_STEP, "run")
      answer = @llm_reviewer.call(@version, provider, locale: setting.default_locale)
      answer.usage.each { UsageRecord.from_worker(@version, it).save! }
      answer.findings.each { record(it) }
      step(PackageVersion::REVIEW_STEP, "ok")
    rescue => error # whatever went wrong, a review never rejects
      @log.error("intake.review_failed", package_version_id: @version.id, error_class: error.class.name)
      reason = error.respond_to?(:reason) ? {"reason" => error.reason} : {}
      record("stage" => "s7", "category" => "review_unavailable", "severity" => "info", "path" => ".",
        "message" => "The LLM review couldn't run (#{error.class.name.split("::").last})", "data" => reason)
      step(PackageVersion::REVIEW_STEP, "fail")
    end

    def finish(started)
      status = Review.verdict(@version.findings.reload)
      @version.update!(status:, checked_at: Time.current)
      unless status == "rejected"
        describe_package
        @version.carry_bindings_over!
      end
      @broadcaster.publish("package_version:#{@version.id}", {verdict: status})
      @broadcaster.publish("agents", {refresh: true})
      @log.info("intake.finished", package_version_id: @version.id, status:, count: @version.findings.size,
        duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
      status
    end

    # The agents list describes a package in the words of its latest version that passed.
    def describe_package
      description = @version.manifest.to_h["description"]
      @version.package.update!(description: description.is_a?(String) ? description[0, 500] : nil)
    end

    def step(key, state)
      @version.step_states = @version.step_states.merge(key => state)
      @version.update_columns(step_states: @version.step_states, updated_at: Time.current)
      @running = (state == "run") ? key : nil
      @broadcaster.publish("package_version:#{@version.id}", {step: key, state:})
      true
    end

    # A failed step: the ones after it stay todo.
    def stop(key)
      step(key, "fail")
      false
    end

    def blocking?(*stages) = @version.findings.where(stage: stages, severity: Finding::BLOCKING).exists?

    # One finding from a cell, step or review hash (nexo_pack's to_h shape).
    def record(attributes)
      @version.findings.create!(
        stage: attributes["stage"], category: attributes["category"], severity: attributes["severity"],
        path: attributes["path"].to_s.presence || ".", line: attributes["line"].is_a?(Integer) ? attributes["line"] : nil,
        message: attributes["message"].to_s[0, 2000].presence || attributes["category"], data: attributes["data"].is_a?(Hash) ? attributes["data"] : {}
      )
    end
  end
end
