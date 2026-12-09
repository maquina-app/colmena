# frozen_string_literal: true

require_relative "../../lib/colmena/event_stream"

# "Bandeja": runs waiting for a person, newest hold first, and the decision pane for one of them.
# Everyone reads; only Policy :decide sees arguments and decides (POST /runs/:id/decisions).
App.hash_branch("inbox") do |r|
  authorize! :read

  # GET /inbox/events: one <turbo-stream action="refresh"> per "inbox" publish, at most every 2 s.
  r.get("events") { inbox_refresh_events }

  # GET /inbox/count: the top bar's count, replaced on every "inbox" publish (never a refresh).
  r.get("count") { inbox_count_events }

  # GET /inbox: the newest item, by its own URL, so a refresh never swaps the pane under the
  # person reading it; the empty state when nothing waits.
  r.get(true) do
    newest = Run.waiting.pick(:id)
    newest ? r.redirect("/inbox/#{newest}", 302) : inbox_page
  end

  # GET /inbox/:run_id: that item; one that no longer waits goes back to /inbox, without a notice.
  r.get(Integer) do |run_id|
    next r.redirect("/inbox", 302) unless Run.suspended.exists?(id: run_id)

    inbox_page(run_id:)
  end
end

class App
  INBOX_SIZE = 50

  private

  # The desk: the queue (at most 3 queries: runs with their agent, the last held event ids, those
  # events), the selected run's decision pane and the decisions made today in the viewer's zone.
  # `decision` is a refused Decision (422), shown with its errors.
  def inbox_page(run_id: nil, decision: nil, status: 200)
    response.status = status
    queue = Run.waiting.joins(:package).select("runs.*", "packages.name AS agent_name").limit(INBOX_SIZE).to_a
    hold_ids = RunEvent.where(run_id: queue.map(&:id), kind: "held").group(:run_id).maximum(:id)
    holds = RunEvent.where(id: hold_ids.values).index_by(&:run_id)
    selected = run_id ? Run.includes(:package, :started_by, :trigger).find_by(id: run_id) : queue.first
    view "inbox/index", locals: {queue:, holds:, selected:, hold: selected && (holds[selected.id] || selected.pending_hold), decision:,
                                 decided_today: Decision.since(Time.zone.now.beginning_of_day).count},
      layout_opts: {locals: {desk: true}}
  end

  def inbox_refresh_events
    refresh = %(<turbo-stream action="refresh"></turbo-stream>)
    body = Colmena::EventStream.new("inbox", snapshot: -> { [[], false] }, update: ->(message) { [message ? [refresh] : [], false] },
      alive: session_check, throttle: RUNS_REFRESH_EVERY)
    request.halt [200, {"content-type" => "text/event-stream", "cache-control" => "no-store", "x-accel-buffering" => "no"}, body]
  end

  def inbox_count_events
    locale = I18n.locale
    frame = lambda do
      I18n.with_locale(locale) do
        count = Run.suspended.count
        [%w[inbox-count inbox-count-mobile inbox-count-bar].map { turbo_stream("replace", it, render("layouts/_inbox_count", locals: {count:, id: it})) }, false]
      end
    end
    body = Colmena::EventStream.new("inbox", snapshot: frame, update: ->(_message) { frame.call }, alive: session_check)
    request.halt [200, {"content-type" => "text/event-stream", "cache-control" => "no-store", "x-accel-buffering" => "no"}, body]
  end

  # The toast after a decision.
  def decision_notice(decision)
    case decision.kind
    when "approve" then t("inbox.notices.approved")
    when "approve_always" then t("inbox.notices.approved_always", tool: decision.tool)
    when "decline" then decision.reason.present? ? t("inbox.notices.declined_with_reason") : t("inbox.notices.declined")
    else t("inbox.notices.answered")
    end
  end
end
