# frozen_string_literal: true

require "active_support/number_helper"
require "json"

# Words for runs: status dots, cost, tokens, durations, who started a run and each step's line.
module RunsHelper
  STATUS_VARIANTS = {"queued" => "queued", "running" => "running", "cancelling" => "running", "suspended" => "waiting",
                     "done" => "done", "failed" => "failed", "cancelled" => "cancelled", "interrupted" => "off"}.freeze
  TABS = %w[steps conversation input outputs].freeze
  # The trace dot each event kind shows (a tool's depends on whether it worked).
  # A step that only records something (it started, it thought) is a "note", never the hollow
  # "not started" ring. A hold waits for a person only while it is the run's pending one (#event_state).
  EVENT_STATES = {"started" => "note", "model_call" => "note", "held" => "note", "decided" => "ok", "limit" => "fail", "cancelled" => "note",
                  "interrupted" => "fail", "failed" => "fail", "finished" => "ok", "memory_tainted" => "note", "memory_dropped" => "fail",
                  "memory_saved" => "ok", "memory_discarded" => "note", "output_saved" => "ok"}.freeze
  # [status variant, label key under runs.facts.delivery] for an OutputDelivery's status.
  DELIVERY_STATUSES = {"pending" => %w[queued sending], "delivered" => %w[done delivered], "failed" => %w[failed failed],
                       "dropped" => %w[off dropped]}.freeze
  # Keys a memory step's sub-line lists before "and N more".
  EVENT_KEYS_SHOWN = 10

  # [variant, label] for components/status.
  def run_status(run) = [STATUS_VARIANTS.fetch(run.status), t("runs.status.#{run.status}")]

  def run_path(run, tab = "steps") = (tab == "steps") ? "/runs/#{run.id}" : "/runs/#{run.id}/#{tab}"

  # /runs/:id/outputs/:name: the download (always an attachment).
  def run_output_path(run, output) = "/runs/#{run.id}/outputs/#{output.name}"

  # "512 B", "12.3 KB" or "1.5 MB".
  def output_size(bytes)
    if bytes < 1024 then t("runs.outputs.bytes", count: bytes)
    elsif bytes < 1024 * 1024 then t("runs.outputs.kilobytes", size: format("%.1f", bytes / 1024.0))
    else t("runs.outputs.megabytes", size: format("%.1f", bytes / 1024.0 / 1024))
    end
  end

  # [variant, label] for the Delivery fact.
  def output_delivery_status(delivery)
    variant, key = DELIVERY_STATUSES.fetch(delivery.status)
    [variant, t("runs.facts.delivery_statuses.#{key}")]
  end

  def run_tabs(run, current) = TABS.map { {label: t("runs.tabs.#{it}"), href: run_path(run, it), current: it == current} }

  # "2 runs waiting for a person and 1 run in progress" for a Run::Stake, naming only what it holds.
  def runs_at_stake(stake)
    parts = {"waiting" => stake.waiting, "running" => stake.running}.select { |_, count| count.positive? }
    parts.map { |key, count| t("runs.at_stake.#{key}", count:) }.join(" #{t("runs.at_stake.and")} ")
  end

  # A connection change's notice, naming the runs its worker restart interrupted (BindingTarget).
  def restart_notice(notice, record)
    stake = record.interrupted
    stake&.any? ? t("connections.notices.with_interruptions", notice:, list: runs_at_stake(stake)) : notice
  end

  # A model's prices per million tokens: "$0.30 in · $0.006 cached · $1.20 out", only those set.
  def model_price_line(price)
    ModelPrice::KINDS.filter_map do |kind|
      dollars = price.dollars(kind) or next
      whole, cents = dollars.split(".")
      t("connections.prices.line.#{kind}", price: "$#{whole}.#{cents.to_s.ljust(2, "0")}")
    end.join(" · ")
  end

  # "$0.007" under a dollar, "$4.82" from one up, "—" without a price.
  def run_cost(micros)
    return "—" if micros.nil?

    dollars = micros.to_f / Run::MICROS
    (dollars < 1) ? format("$%.3f", dollars) : format("$%.2f", dollars)
  end

  # "3.1k", or "—" before any usage.
  def run_tokens(run)
    total = run.total_tokens
    total.zero? ? "—" : format("%.1fk", total / 1000.0)
  end

  # The run's cost, "—" before any usage. A call without a price (Run#unpriced?) never reads as
  # free: "no price" when nothing was priced, "$0.012+" when part was.
  def run_cost_shown(run, unpriced: run.unpriced?)
    return "—" if run.total_tokens.zero? && run.cost_micros.zero?

    priced_cost(run.cost_micros, unpriced:)
  end

  # The run page's Cost: "—" before any usage, "No price", or "$0.012 USD".
  def run_cost_fact(run)
    return t("runs.facts.none") if run.total_tokens.zero?

    unpriced = run.unpriced?
    (unpriced && run.cost_micros.zero?) ? t("runs.cost.no_price") : t("runs.facts.cost_value", cost: priced_cost(run.cost_micros, unpriced:))
  end

  # The 7-day lede for Run::Summary, its cost read the same way.
  def runs_lede(summary)
    runs = t("runs.index.runs", count: summary.count)
    # Counted as the status filter counts: "3 fallaron, 1 interrumpida", not one sum of both.
    failed = t("runs.index.failed", count: summary.failed)
    failed = t("runs.index.failed_and_interrupted", failed:, interrupted: t("runs.index.interrupted", count: summary.interrupted)) if summary.interrupted.positive?
    if summary.unpriced? && summary.cost_micros.zero? then t("runs.index.lede_no_price", runs:, failed:)
    else t("runs.index.lede", runs:, failed:, cost: priced_cost(summary.cost_micros, unpriced: summary.unpriced?))
    end
  end

  def priced_cost(micros, unpriced:)
    return run_cost(micros) unless unpriced

    micros.zero? ? t("runs.cost.no_price") : "#{run_cost(micros)}+"
  end

  def delimited(number) = ActiveSupport::NumberHelper.number_to_delimited(number.to_i)

  # "42 s", "2 min 14 s", "1 h 3 min"; "—" for nil.
  # The Entorno fact in plain words; who keeps the server (Policy :manage_packages) also gets the
  # backend and the OS user, which only they can act on.
  def run_environment(run)
    return t("runs.facts.none") if run.sandbox_backend.blank?
    return t("runs.facts.environment_plain") unless can?(:manage_packages)

    t("runs.facts.environment_value", backend: run.sandbox_backend, user: worker_user)
  end

  # The Duración fact: how long it took, or for a run still going, how long so far.
  def run_duration_fact(run)
    return run_duration(run.duration) if run.duration || run.started_at.nil?

    t("runs.facts.so_far", duration: run_duration(Time.current - run.started_at))
  end

  def run_duration(seconds)
    return "—" if seconds.nil?

    seconds = seconds.round
    if seconds < 60 then t("runs.duration.seconds", s: seconds)
    elsif seconds < 3600 && (seconds % 60).zero? then t("runs.duration.whole_minutes", m: seconds / 60)
    elsif seconds < 3600 then t("runs.duration.minutes", m: seconds / 60, s: seconds % 60)
    else t("runs.duration.hours", h: seconds / 3600, m: (seconds % 3600) / 60)
    end
  end

  # "A mano, Itzel Moreno", "Reintento de run_41, Itzel Moreno", "Horario daily-refunds",
  # "Webhook linear-issues, entrada no confiable"; a manual run from a trigger names it.
  def run_started_by(run)
    name = run_starter(run)
    line = case run.source
    when "schedule", "webhook" then t("runs.started_by.#{run.source}", trigger: run_trigger_name(run))
    when "retry" then t("runs.started_by.retry", run: "run_#{run.retry_of_id}", name:)
    else
      manual = t("runs.started_by.manual", name:)
      run.trigger_id ? t("runs.started_by.from_trigger", line: manual, trigger: run_trigger_name(run)) : manual
    end
    run.trusted_input ? line : t("runs.started_by.untrusted", line:)
  end

  # "Versión 1.4.0, iniciada a mano por Itzel Moreno hoy a las 10:41."
  def run_lede(run)
    at = run.created_at.in_time_zone
    time = (at.to_date == Time.zone.today) ? t("runs.show.today_at", time: at.strftime("%H:%M")) : t("runs.show.on_date", date: format_time(at))
    key = if %w[schedule webhook].include?(run.source) then run.source
    elsif run.retry_of_id then "retry"
    elsif run.trigger_id then "manual_trigger"
    else "manual"
    end
    t("runs.show.lede.#{key}", version: run.package_version.version, name: run_starter(run), time:,
      run: "run_#{run.retry_of_id}", trigger: run_trigger_name(run), trust: run.trusted_input ? "" : t("runs.show.untrusted"))
  end

  # Why a failed or interrupted run stopped, for the head: the stored error (the failed step keeps
  # only its first 200 characters), or what an interruption means. Nil for any other run.
  def run_failure_reason(run)
    if run.failed? then run.error_message.presence
    elsif run.interrupted? then t("runs.show.interrupted_reason")
    end
  end

  # A failed run's error read in plain words, by what it says: [kind, sentence], or nil for an error
  # it doesn't recognize. A rejected or forbidden key won't pass on a retry, so the run page sends
  # the person to Conexiones first (#run_needs_connection?).
  FAILURE_HINTS = {"unauthorized" => /\b401\b|unauthori[sz]ed|invalid[ _-]api[ _-]key/i, "forbidden" => /\b403\b|forbidden/i,
                   "rate_limited" => /\b429\b|rate[ _-]?limit/i, "timeout" => /timed?[ _-]?out\b|timeout/i}.freeze

  def run_failure_hint(run)
    kind = run_failure_kind(run)
    t("runs.show.hints.#{kind}") if kind
  end

  # "unauthorized", "timeout"…: which FAILURE_HINTS a failed run's error matches, or nil.
  def run_failure_kind(run)
    return unless run.failed? && run.error_message.present?

    FAILURE_HINTS.find { |_, pattern| run.error_message.match?(pattern) }&.first
  end

  # Why a run stopped, short enough for its list row: "Llave rechazada", "Tiempo agotado", the
  # error's start for an unknown one, "El proceso se detuvo" for an interruption. Nil otherwise.
  def run_failure_label(run)
    if (kind = run_failure_kind(run)) then t("runs.failure_kinds.#{kind}")
    elsif run.failed? then run.error_message.to_s.truncate(70).presence
    elsif run.interrupted? then t("runs.failure_kinds.interrupted")
    end
  end

  # A failure a second try usually fixes (a timeout, a rate limit, an interruption): the list
  # offers Retry on its row. A rejected key or a bug won't pass again, so it doesn't.
  def run_retry_inline?(run)
    run.retryable? && !run.purged? && (run.interrupted? || %w[timeout rate_limited].include?(run_failure_kind(run)))
  end

  def run_needs_connection?(run)
    run.failed? && run.error_message.to_s.match?(Regexp.union(FAILURE_HINTS.values_at("unauthorized", "forbidden")))
  end

  # "1 herramienta falló: linear.add_label" for a run that finished done though a tool call failed;
  # nil when nothing failed or the run's status already says so.
  def run_partial_failure(run, names)
    return unless run.done? && names.present?

    shown = names.uniq
    t("runs.partial_failure", count: names.size, tools: shown.first(3).join(", ") + ((shown.size > 3) ? ", …" : ""))
  end

  # [state, text, sub, mono] for an event's trace step: mono is the tool name the text carries,
  # set in monospace by the step.
  def run_event_line(event)
    data = event.data
    state = (event.kind == "held" && pending_hold?(event)) ? "wait" : event_state(event.kind, data)
    text, sub = event_words(event.kind, data)
    sub = [held_effect(event), sub].compact.join(". ") if state == "wait"
    [state, text, sub, {"tool" => data["name"], "held" => data["tool"]}[event.kind].presence]
  end

  # "HH:MM:SS" in the viewer's zone.
  def run_event_time(event) = event.occurred_at.in_time_zone.strftime("%H:%M:%S")

  # "openai" → "OpenAI"; a provider the app doesn't know is shown as written.
  def provider_name(provider) = ProviderConfig::PROVIDERS.dig(provider.to_s, :name) || provider

  def pretty_json(value) = JSON.pretty_generate(value)

  # A conversation message that is a JSON object or array (the run's input), laid out to read;
  # nil for plain text.
  def message_json(content)
    value = JSON.parse(content.to_s)
    pretty_json(value) if value.is_a?(Hash) || value.is_a?(Array)
  rescue JSON::ParserError
    nil
  end

  # The run's facts: "Itzel Moreno aprobó reply_to_ticket a las 10:42", "… rechazó … a las 10:42: “reason”".
  def decision_line(decision)
    time = decision.decided_at.in_time_zone.strftime("%H:%M")
    name = decision.user&.display_name || t("team.former_member")
    line = t("runs.decisions.#{decision.kind}", name:, time:, tool: decision.tool)
    decision.reason.present? ? t("runs.decisions.with_reason", line:, reason: decision.reason) : line
  end

  private

  def run_starter(run) = run.started_by&.display_name || t("runs.someone")

  # The trigger's name, or "(eliminado)" once it is gone (runs.trigger_id nullified).
  def run_trigger_name(run) = run.trigger&.name || t("runs.deleted_trigger")

  # What a waiting hold would do, for someone who decides: "Mover 1,250.00 MXN a Cafetería La
  # Parroquia". Real values, so nil for everyone else, and for a call with no amount or recipient.
  def held_effect(event) = can?(:decide) ? effect_title(hold_effect(event)) : nil

  # Rosa only while the hold still waits: once decided, it is history.
  def pending_hold?(event) = event.run.suspended? && event.run.pending_hold&.id == event.id

  def event_state(kind, data)
    case kind
    when "tool" then tool_failed?(data) ? "fail" : "ok"
    when "output_delivery" then delivered?(data) ? "ok" : "fail"
    else EVENT_STATES.fetch(kind, "todo")
    end
  end

  def delivered?(data) = OutputDelivery.delivered_status?(data["status"])

  def event_words(kind, data)
    case kind
    when "started" then [t("runs.events.started", version: data["version"].to_s), nil]
    when "model_call" then [t("runs.events.model_call"), model_call_sub(data)]
    when "tool" then [t(tool_failed?(data) ? "runs.events.tool_failed" : "runs.events.tool", name: data["name"].to_s), data["summary"].to_s[0, 200].presence]
    when "held" then held_words(data)
    when "decided" then decided_words(data)
    when "limit" then [limit_text(data), nil]
    when "cancelled" then [data["by"] ? t("runs.events.cancelled_by", name: data["by"]) : t("runs.events.cancelled"), nil]
    when "interrupted" then [t("runs.events.interrupted"), nil]
    when "failed" then [t("runs.events.failed"), data["error"].to_s.presence]
    when "memory_tainted" then [t((data["listing"] == true) ? "runs.events.memory_tainted_listing" : "runs.events.memory_tainted", key: data["key"].to_s), nil]
    when "memory_dropped" then [t("runs.events.memory_dropped", limit: memory_limit(data["limit"])), memory_keys(data["keys"])]
    when "memory_saved" then memory_saved_words(data)
    when "memory_discarded" then [t("runs.events.memory_discarded", count: Array(data["keys"]).size), memory_keys(data["keys"])]
    when "output_saved" then [t(data["replaced"] ? "runs.events.output_replaced" : "runs.events.output_saved", name: data["name"].to_s, size: output_size(data["byte_size"].to_i)), nil]
    when "output_delivery" then delivery_words(data)
    else [t("runs.events.finished"), nil]
    end
  end

  def tool_failed?(data) = data["ok"] == false

  def model_call_sub(data)
    tokens = t("runs.events.tokens", input: delimited(data["input_tokens"]), output: delimited(data["output_tokens"]))
    ms = data["duration_ms"]
    ms.is_a?(Numeric) ? "#{tokens}, #{format("%.1f s", ms / 1000.0)}" : tokens
  end

  def decided_words(data)
    decision = Decision.includes(:user).find_by(id: data["decision_id"])
    name = decision&.user&.display_name || t("team.former_member")
    [t("runs.events.decided.#{decision&.kind || "approve"}", name:), nil]
  end

  def held_words(data)
    return [t("runs.events.held_question"), nil] if data["awaiting"] == "input"

    tool = data["tool"].to_s
    capability = data["capability"].to_s
    # A capability that isn't one of ours is shown as written, never used as a key's default.
    verb = PackageVersion::TOOL_CAPABILITIES.include?(capability) ? t("runs.events.verbs.#{capability}") : capability
    [t("runs.events.held", tool:), t("runs.events.held_sub", tool:, verb:)]
  end

  # "200 keys" or "1 MB": the agent memory limit a done run's writes went over.
  def memory_limit(limit) = t((limit == "keys") ? "runs.events.memory_limits.keys" : "runs.events.memory_limits.bytes")

  # "Saved to memory: 2 keys" (the keys saved) over "last_seen_at, cursor; deleted: draft"; a run
  # that only deleted reads "Deleted from memory: 1 key" over "draft".
  def memory_saved_words(data)
    saved = Array(data["saved"])
    deleted = Array(data["deleted"])
    return [t("runs.events.memory_deleted", count: deleted.size), memory_keys(deleted)] if saved.empty?

    sub = [memory_keys(saved), deleted.any? ? t("runs.events.memory_deleted_keys", keys: memory_keys(deleted)) : nil].compact.join("; ")
    [t("runs.events.memory_saved", count: saved.size), sub]
  end

  # "a, b, c", the first EVENT_KEYS_SHOWN then "and N more"; nil without keys.
  def memory_keys(keys)
    keys = Array(keys).map(&:to_s)
    return if keys.empty?

    shown = keys.first(EVENT_KEYS_SHOWN).join(", ")
    (keys.size > EVENT_KEYS_SHOWN) ? t("runs.events.and_more", list: shown, count: keys.size - EVENT_KEYS_SHOWN) : shown
  end

  # "Sent the result and files (attempt 1)" over "200", or "Couldn't send the result and files
  # (attempt 2)" over why: the HTTP status or a reason word (private_address, too_large…).
  def delivery_words(data)
    status = data["status"].to_s[0, 40]
    reason = delivery_reason(status)
    [t(delivered?(data) ? "runs.events.output_delivered" : "runs.events.output_delivery_failed", attempt: data["attempt"].to_i), reason]
  end

  # A failed output delivery's reason word in words (private_address, too_large…), else as is.
  def delivery_reason(status)
    I18n.exists?("runs.events.delivery_reasons.#{status}") ? t("runs.events.delivery_reasons.#{status}") : status
  end

  def limit_text(data)
    if data["reason"] == "max_cost" then t("runs.events.limit_cost", usd: format("$%.2f", data["usd"].to_f))
    else t("runs.events.limit_time", duration: run_duration(data["seconds"]))
    end
  end
end
