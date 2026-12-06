# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "sandbox"
require_relative "pending_runtime"
require_relative "reflector"
require_relative "install"
require_relative "reflect"
require_relative "review"

module Intake
  # Takes one package version from uploaded to its verdict, step by step: unpack, manifest and
  # code in the cell; install; reflect; compare with the active version. Each step's state is
  # saved in step_states and published on "package_version:<id>"; the verdict also refreshes
  # "agents". Idempotent: it starts by clearing the version's findings, steps and acknowledgement.
  # No transaction spans the cell or the reflector.
  class Pipeline
    def initialize(version, cell: Cell.new, installer: PendingRuntime.new, reflector: PendingRuntime.new,
      broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
      @version = version
      @cell = cell
      @installer = installer
      @reflector = reflector
      @broadcaster = broadcaster
      @log = log
    end

    # Runs every step and returns the verdict status. Any error ends the version rejected with an
    # s0/internal_error finding; only its class is logged.
    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      reset
      cell_steps && install && reflect && compare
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
    # unless the one holding the number was rejected: that one gives it up, so a fixed package
    # keeps its number.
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
      return conflict(number) if holder && !holder.rejected?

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

    def install = runtime_step("install", Install.new(@installer))

    def reflect = runtime_step("reflect", Reflect.new(@reflector))

    # Install or reflect: a pending runtime shows "wait" and writes the one s4/pending_runtime note.
    def runtime_step(key, worker)
      step(key, "run")
      state, findings = worker.call(@version)
      findings.each { record(it) }
      pending! if state == "wait"
      step(key, state)
      state != "fail"
    end

    def pending!
      return if @version.findings.exists?(category: "pending_runtime")

      record("stage" => "s4", "category" => "pending_runtime", "severity" => "info", "path" => "nexo.yml",
        "message" => "Install and reflection wait for the agent runtime")
    end

    def compare
      step("compare", "run")
      active = @version.package.active_version
      Review.changes(@version, active).each { record(it) }
      step("compare", "ok")
    end

    def finish(started)
      status = Review.verdict(@version.findings.reload)
      @version.update!(status:, checked_at: Time.current)
      describe_package unless status == "rejected"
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
