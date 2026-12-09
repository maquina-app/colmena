# frozen_string_literal: true

require_relative "../../lib/colmena/event_stream"

# "Ejecuciones": every run, one URL per run tab, and their live updates. Everyone reads; owners,
# maintainers and operators cancel and retry (Policy :run).
App.hash_branch("runs") do |r|
  authorize! :read

  # GET /runs?status=&agent=&source=&trigger=<name>&before=<id>: newest first, Run::PER_PAGE a page.
  # It also lowers the top bar's failure count: the first page of the whole list clears it, a
  # filtered list or a later page only the failures it shows. Not on Turbo's hover prefetch
  # (X-Sec-Purpose), which would clear it before anyone looked.
  r.get(true) { runs_index(r.params, mark_seen: !prefetch?) }

  # GET /runs/events: one <turbo-stream action="refresh"> per "runs" publish, at most every 2 s.
  r.get("events") { runs_refresh_events }

  r.on Integer do |id|
    run = Run.includes(:package, :package_version, :started_by, :retry_of, :cancel_requested_by, :trigger).find_by(id:)
    next unless run

    # GET /runs/:id (Steps), /runs/:id/conversation, /runs/:id/input, /runs/:id/outputs.
    # Opening a failed or interrupted run takes it off the top bar's count.
    r.get(true) do
      current_user.saw_failures!([run]) if run.failure? && !prefetch?
      view "runs/show", locals: {run:, events: run.recent_events}
    end
    r.get("conversation") { view "runs/conversation", locals: {run:} }
    r.get("input") { view "runs/input", locals: {run:} }
    r.get("outputs") do
      outputs = run.listed_outputs.to_a
      view "runs/outputs", locals: {run:, outputs:, previews: can?(:download_outputs) ? RunOutput.previews(outputs) : {}}
    end

    # GET /runs/:id/outputs/:name: the file, always as an attachment (operator and up).
    r.get("outputs", String) do |name|
      authorize! :download_outputs
      output = run.download_output!(name, by: current_user)
      send_output(output) if output
    end

    # GET /runs/:id/events?after=<event id>: SSE, the same partials as the page.
    r.get("events") { run_events(run, after: r.params["after"]) }

    # POST /runs/:id/cancellation.
    r.post "cancellation" do
      authorize! :run
      flash["notice"] = run.cancel!(by: current_user) ? t("runs.notices.cancelling") : t("runs.notices.already_finished")
      r.redirect run_path(run)
    end

    # POST /runs/:id/decisions with kind, held_event_id, reason, answer: a person decides the
    # held call or question (Decision.record!), then the Inbox selects the next item. Already
    # decided (or cancelled meanwhile) goes back with who decided; invalid is the Inbox again, 422.
    r.post "decisions" do
      authorize! :decide
      decision = Decision.record!(run:, user: current_user, kind: r.params["kind"].to_s, held_event_id: r.params["held_event_id"],
        reason: r.params["reason"]&.to_s, answer: r.params["answer"]&.to_s)
      flash["notice"] = decision_notice(decision)
      r.redirect "/inbox"
    rescue Decision::AlreadyDecided => e
      decided_by = e.decision&.user&.display_name
      flash["notice"] = decided_by ? t("inbox.notices.already_decided", name: decided_by) : t("inbox.notices.no_longer_waiting")
      r.redirect "/inbox"
    rescue ActiveRecord::RecordInvalid => e
      inbox_page(run_id: run.id, decision: e.record, status: 422)
    end

    # POST /runs/:id/retries: the new run, or back with why not.
    r.post "retries" do
      authorize! :run
      retried = run.retry!(by: current_user)
      next r.redirect(run_path(retried)) if retried

      flash["notice"] = t("runs.notices.retry_refused")
      r.redirect run_path(run)
    end
  end
end

class App
  # Targets every run frame replaces.
  RUN_TARGETS = %w[run-status run-actions run-facts run-working].freeze
  RUNS_REFRESH_EVERY = 2

  private

  # Turbo's hover prefetch, which isn't a visit: application.js stops it for these pages, and the
  # header covers any that slips through.
  def prefetch? = request.env["HTTP_X_SEC_PURPOSE"] == "prefetch"

  def runs_index(params, mark_seen: false)
    filters = {status: params["status"].to_s.presence, agent: params["agent"].to_s.presence, source: params["source"].to_s.presence,
               trigger: params["trigger"].to_s.then { (it.size <= Trigger::MAX_NAME && it.match?(Trigger::NAME_FORMAT)) ? it : nil }}
    scope = Run.filtered(**filters)
    runs = scope.filtered(before: params["before"]).newest_first.limit(Run::PER_PAGE)
      .includes(:package_version, :started_by, :package, :trigger).to_a
    if mark_seen
      (filters.values.none? && params["before"].blank?) ? current_user.saw_runs! : current_user.saw_failures!(runs)
    end
    view "runs/index", locals: {runs:, filters:, page: runs_page(scope, runs), summary: Run.summary, unpriced: Run.unpriced_ids(runs),
                                failed_tools: RunEvent.failed_tools(runs.select(&:done?).map(&:id)),
                                packages: Package.order(:name).limit(Package::PER_PAGE).pluck(:name)}
  end

  # The pager: where this page starts in the filtered list, the total, and the `before` of the
  # newer (nil: the first page) and older pages.
  def runs_page(scope, runs)
    return {first: 0, last: 0, total: 0} if runs.empty?

    newer_runs = scope.where(Run.arel_table[:id].gt(runs.first.id))
    newer_count = newer_runs.count
    newer_ids = newer_runs.order(id: :asc).limit(Run::PER_PAGE).pluck(:id)
    newer = (newer_count > Run::PER_PAGE) ? newer_ids.last + 1 : :first if newer_count.positive?
    {first: newer_count + 1, last: newer_count + runs.size, total: scope.count, newer:,
     older: scope.where(Run.arel_table[:id].lt(runs.last.id)).exists? ? runs.last.id : nil}
  end

  # The Run now dialog's 422: the Overview again, dialog open, the first error under the field.
  def run_now_refused(package, version, input, error)
    response.status = 422
    view "agents/overview", locals: {package:, version:, run_input: input, run_error: error}
  end

  def runs_refresh_events
    refresh = %(<turbo-stream action="refresh"></turbo-stream>)
    body = Colmena::EventStream.new("runs", snapshot: -> { [[], false] }, update: ->(message) { [message ? [refresh] : [], false] },
      alive: session_check, throttle: RUNS_REFRESH_EVERY)
    request.halt [200, {"content-type" => "text/event-stream", "cache-control" => "no-store", "x-accel-buffering" => "no"}, body]
  end

  def run_events(run, after:)
    locale = I18n.locale
    zone = Time.zone
    last = Colmena.integer_param(after) || 0
    frames = lambda do
      I18n.with_locale(locale) do
        Time.use_zone(zone) do
          run.reload
          events = run.recent_events(after: last)
          last = events.last.id if events.any?
          run_frames(run, events)
        end
      end
    end
    body = Colmena::EventStream.new("run:#{run.id}", snapshot: frames, update: ->(_message) { frames.call }, alive: session_check)
    request.halt [200, {"content-type" => "text/event-stream", "cache-control" => "no-store", "x-accel-buffering" => "no"}, body]
  end

  # New events appended, the head and facts replaced; once finished, the stream source removed
  # (so the browser stops reconnecting) and a refresh, which morphs in whatever the tab shows at
  # the end (result, conversation). [frames, done].
  def run_frames(run, events)
    frames = events.map { turbo_stream("append", "run-events", render("runs/_event", locals: {event: it})) }
    # A decision ends its hold's wait: the held step, already shown, drops its rosa.
    if events.any? { it.kind == "decided" }
      frames += run.events.where(kind: "held").map { turbo_stream("replace", "run-event-#{it.id}", render("runs/_event", locals: {event: it})) }
    end
    frames += RUN_TARGETS.map { turbo_stream("replace", it, render("runs/_#{it.delete_prefix("run-")}", locals: {run:})) }
    return [frames, false] unless run.finished?

    [frames << turbo_stream("remove", "run-source") << %(<turbo-stream action="refresh"></turbo-stream>), true]
  end

  # A run's saved file: always an attachment with nosniff, never cached, so package-made HTML can't
  # run on Colmena's origin (shared with GET /api/runs/:id/outputs/:name).
  def send_output(output)
    headers = {"content-type" => output.content_type, "content-disposition" => %(attachment; filename="#{output.name}"),
               "x-content-type-options" => "nosniff", "cache-control" => "no-store"}
    request.halt [200, headers, [output.content.to_s.b]]
  end

  # Who workers run as here: what the supervisors' probe found, else the configured user.
  def worker_user = Runtime::Supervisors.default.availability&.user || ENV.fetch("COLMENA_WORKER_USER", "colmena-worker")
end
