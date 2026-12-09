# frozen_string_literal: true

require_relative "../../lib/colmena/event_stream"

# The intake page of one upload and its live steps (every role reads).
App.hash_branch("package_versions") do |r|
  authorize! :read

  r.on Integer do |id|
    version = PackageVersion.includes(:package, :uploaded_by).find_by(id:)
    next unless version

    # GET /package_versions/:id.
    r.get(true) { view "package_versions/show", locals: {version:} }

    # GET /package_versions/:id/events: SSE, <turbo-stream> frames from the same partials.
    r.get("events") { intake_events(version) }
  end
end

class App
  INTAKE_FINISH_TARGETS = %w[intake-name intake-status intake-foot].freeze

  private

  def intake_events(version)
    locale = I18n.locale
    zone = Time.zone
    localized = ->(&block) { I18n.with_locale(locale) { Time.use_zone(zone, &block) } }
    snapshot = -> { localized.call { intake_frames(version.reload, steps: version.steps) } }
    update = lambda do |message|
      localized.call do
        version.reload
        intake_frames(version, steps: version.steps_to_show(message.is_a?(Hash) ? message[:step] : nil))
      end
    end
    body = Colmena::EventStream.new("package_version:#{version.id}", snapshot:, update:, alive: session_check)
    request.halt [200, {"content-type" => "text/event-stream", "cache-control" => "no-store", "x-accel-buffering" => "no"}, body]
  end

  # Frames for the given steps, and once the verdict is in, the head, status and foot plus the
  # removal of the stream source (so the browser stops reconnecting). [frames, done].
  def intake_frames(version, steps:)
    frames = steps.map { turbo_stream("replace", "intake-step-#{it}", render("agents/_intake_step", locals: {version:, key: it})) }
    return [frames, false] unless version.finished?

    frames += INTAKE_FINISH_TARGETS.map { turbo_stream("replace", it, render("agents/_#{it.tr("-", "_")}", locals: {version:})) }
    # The review row shown while checking, when it didn't run (the version was already rejected).
    if Setting.current&.llm_review_provider_config_id && !steps.include?(PackageVersion::REVIEW_STEP)
      frames << turbo_stream("remove", "intake-step-#{PackageVersion::REVIEW_STEP}")
    end
    [frames << turbo_stream("remove", "intake-source"), true]
  end
end
