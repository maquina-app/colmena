# frozen_string_literal: true

require "bigdecimal"
require "json"
require_relative "../../lib/colmena/broadcaster"

# One execution of a package version, pinned to that version for life (activation never moves
# it). The runs table is the queue: Run.start! is the only code that writes "queued", and the
# runtime claims a run with a conditional UPDATE (Run.claim). Models signal the runtime only
# through Colmena::Broadcaster channels: "dispatcher" (a run is queued), "worker:<version_id>"
# (cancel one), "run:<id>" (its page) and "runs" (the list). Payload, result, error and
# transcripts are encrypted; everything relayed by a worker is already redacted.
class Run < ActiveRecord::Base
  STATUSES = %w[queued running suspended cancelling done failed interrupted cancelled].freeze
  SOURCES = %w[manual retry schedule webhook].freeze
  # A worker holds these: a worker death interrupts them.
  IN_WORKER = %w[running cancelling suspended].freeze
  FINISHED = %w[done failed interrupted cancelled].freeze
  # The finished statuses that count as a failure: the top bar's count, Avisos, a trigger's streak.
  FAILURES = %w[failed interrupted].freeze
  CANCELLABLE = %w[queued running suspended].freeze
  RETRYABLE = %w[failed interrupted cancelled].freeze
  CANCEL_REASONS = %w[user timeout max_cost].freeze
  # What a worker's result may say.
  WORKER_RESULTS = %w[done failed cancelled].freeze
  PER_PAGE = 50
  # The Steps tab shows at most the last this many events.
  EVENTS_SHOWN = 200
  MAX_INPUT_BYTES = 64 * 1024
  MICROS = 1_000_000
  SUMMARY_DAYS = 7

  # The 7-day lede: runs, failed (failed and interrupted), cost in micros, and whether a model
  # call in them had no price (#unpriced?).
  Summary = Data.define(:count, :failed, :interrupted, :cost_micros, :unpriced) do
    def unpriced? = unpriced
  end

  # What a worker restart would interrupt (Run.at_stake): runs waiting for a person (suspended)
  # and running ones (running, cancelling).
  Stake = Data.define(:waiting, :running) do
    def any? = waiting.positive? || running.positive?
  end

  belongs_to :package
  belongs_to :package_version
  belongs_to :started_by, class_name: "User", optional: true
  belongs_to :retry_of, class_name: "Run", optional: true
  belongs_to :cancel_requested_by, class_name: "User", optional: true
  belongs_to :trigger, optional: true
  has_many :events, -> { order(:id) }, class_name: "RunEvent", dependent: :delete_all
  has_many :messages, -> { order(:position) }, class_name: "RunMessage", dependent: :delete_all
  has_many :usage_records, dependent: :delete_all
  # Files the run saved (Colmena.output), kept for every ending; a retry doesn't copy them.
  has_many :outputs, class_name: "RunOutput", dependent: :delete_all
  # The "Send outputs to" POST of a done run of a trigger with a delivery URL.
  has_one :output_delivery, dependent: :delete
  has_many :decisions, -> { order(:id) }, inverse_of: :run

  # serialize first: encryption wraps the JSON text (test/verify/VERIFICATION.md, Workers & runs).
  serialize :payload, coder: JSON
  serialize :result, coder: JSON
  encrypts :payload
  encrypts :result
  encrypts :error_message

  enum :status, STATUSES.index_by(&:itself), validate: true

  validates :source, inclusion: {in: SOURCES}
  validates :cancel_reason, inclusion: {in: CANCEL_REASONS}, allow_nil: true

  scope :newest_first, -> { order(id: :desc) }
  scope :failures, -> { where(status: FAILURES) }
  # Failed and interrupted runs in the lede's window (SUMMARY_DAYS), newest first: home lists them.
  scope :recent_failures, ->(now: Time.current) { where(status: FAILURES, created_at: (now - SUMMARY_DAYS.days)..).newest_first }
  # The Inbox queue: held runs, newest hold first.
  scope :waiting, -> { where(status: "suspended").order(held_at: :desc, id: :desc) }

  # Failed or interrupted: what the top bar counts and a notification announces.
  def failure? = FAILURES.include?(status)

  # POST /agents/:name/runs, #retry! and triggers: queues a run of `version` (the only place a run
  # becomes queued) and wakes the dispatcher and the runs list. trusted_input is the only record
  # of whether the input may steer the agent: false makes the worker ask before any write.
  def self.start!(version:, payload:, started_by:, source: "manual", retry_of: nil, trigger: nil, trusted_input: true,
    broadcaster: Colmena::Broadcaster)
    run = create!(package_id: version.package_id, package_version: version, status: "queued", source:, started_by:, retry_of:, payload:,
      trigger:, trusted_input:)
    broadcaster.publish("dispatcher", {run_id: run.id})
    broadcaster.publish("runs", {run_id: run.id})
    run
  end

  # The dispatcher's claim: queued → running, decided by the database (one UPDATE that must touch
  # one row), so a run is executed once. Writes the started event. True when claimed.
  def self.claim(id, sandbox_backend: nil, broadcaster: Colmena::Broadcaster)
    now = Time.current
    claimed = where(id:, status: "queued").update_all(status: "running", started_at: now, sandbox_backend:, updated_at: now) == 1
    return false unless claimed

    run = find(id)
    run.record_event!("started", {"version" => run.package_version.version}, broadcaster:)
    broadcaster.publish("runs", {run_id: id})
    true
  end

  # After a worker of `version` died: its running, cancelling and suspended runs (only that
  # version's) become interrupted, each with an interrupted event. Returns their ids.
  def self.interrupt_for!(version, broadcaster: Colmena::Broadcaster)
    where(package_version_id: version.id, status: IN_WORKER).ids.select do |id|
      find(id).finish!("interrupted", broadcaster:)
    end
  end

  # The runs a restart of these versions' workers would interrupt (#interrupt_for!), counted.
  def self.at_stake(version_ids)
    counts = where(package_version_id: version_ids, status: IN_WORKER).group(:status).count
    Stake.new(waiting: counts.fetch("suspended", 0), running: counts.fetch("running", 0) + counts.fetch("cancelling", 0))
  end

  # Each package's newest run, by package id: the agents list's "Última ejecución".
  def self.latest_by_package(package_ids)
    where(id: where(package_id: package_ids).group(:package_id).select("MAX(id)")).index_by(&:package_id)
  end

  # GET /runs filters: status, agent (package name), source; keyset paging before an id.
  def self.filtered(status: nil, agent: nil, source: nil, trigger: nil, before: nil)
    runs = all
    runs = runs.where(trigger_id: Trigger.where(name: trigger.to_s).select(:id)) if trigger.present?
    runs = runs.where(status:) if STATUSES.include?(status)
    runs = runs.where(source:) if SOURCES.include?(source)
    runs = runs.where(package_id: Package.where(name: agent.to_s).select(:id)) if agent.present?
    before = Colmena.integer_param(before)
    runs = runs.where(id: ...before) if before
    runs
  end

  # One aggregate query over the last SUMMARY_DAYS days.
  def self.summary(now: Time.current)
    window = where(created_at: (now - SUMMARY_DAYS.days)..)
    count, failed, interrupted, cost = window.pick(
      Arel.sql("COUNT(*)"),
      Arel.sql("COALESCE(SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END), 0)"),
      Arel.sql("COALESCE(SUM(CASE WHEN status = 'interrupted' THEN 1 ELSE 0 END), 0)"),
      Arel.sql("COALESCE(SUM(cost_micros), 0)")
    )
    unpriced = UsageRecord.where(run_id: window.select(:id), cost_micros: nil).exists?
    Summary.new(count: count.to_i, failed: failed.to_i, interrupted: interrupted.to_i, cost_micros: cost.to_i, unpriced:)
  end

  # Text typed into the Run now dialog → [payload, nil], or [nil, error key] (runs.input_errors.*)
  # plus its params. Blank is {}. Over MAX_INPUT_BYTES, not a JSON object, or failing the
  # version's inputs.schema is refused (no version: no schema check).
  def self.parse_input(text, version:)
    text = text.to_s
    return [nil, :too_large, {}] if text.bytesize > MAX_INPUT_BYTES
    return [{}, nil, {}] if text.strip.empty?

    payload = JSON.parse(text)
    return [nil, :not_object, {}] unless payload.is_a?(Hash)

    pointer = version&.input_schema_error(payload)
    pointer ? [nil, :schema, {pointer:}] : [payload, nil, {}]
  rescue JSON::ParserError
    [nil, :not_json, {}]
  end

  def to_param = id.to_s

  # "run_42".
  def label = "run_#{id}"

  # Whether Avisos announces this failed run: the first of its agent's failing streak (no run of
  # the agent failed since its last done run; runs finished together, as a dead worker's are, go by
  # id), and not one its trigger's own FAILING_AT announcement already covers. So an agent that
  # keeps failing says so once until a run of it finishes done.
  def announce_failure?
    return false if trigger && trigger.consecutive_failures >= Trigger::FAILING_AT

    since = Run.where(package_id:, status: "done").where(finished_at: ..finished_at).maximum(:finished_at)
    earlier = Run.where(package_id:, status: FAILURES).where("finished_at < :at OR (finished_at = :at AND id < :id)", at: finished_at, id:)
    !(since ? earlier.where("finished_at > ?", since) : earlier).exists?
  end

  def finished? = FINISHED.include?(status)

  def cancellable? = CANCELLABLE.include?(status)

  def retryable? = RETRYABLE.include?(status)

  def purged? = content_purged_at.present?

  # The run's files without their content; none once purged.
  def listed_outputs = purged? ? RunOutput.none : outputs.listed

  # What a webhook's ?wait answers: {run_id, status}, plus the result and each saved file's name,
  # type and size (never its bytes) once finished on trusted input. A run on untrusted input (a
  # webhook's default, or one tainted on the way) never hands what the agent made of the input
  # back to whoever sent it.
  def wait_answer
    answer = {"run_id" => id, "status" => status}
    return answer unless finished? && trusted_input

    answer.merge("result" => result, "outputs" => listed_outputs.map(&:summary))
  end

  # Seconds from start to finish, nil while unfinished or never started.
  def duration = (finished_at && started_at) ? (finished_at - started_at) : nil

  def total_tokens = input_tokens + output_tokens

  # A model call had no price (ruby_llm's registry doesn't price the model, as with Ollama), so
  # cost_micros counts only the priced ones.
  def unpriced? = usage_records.where(cost_micros: nil).exists?

  # The ids among `runs` with a call that had no price, in one query (the runs list).
  def self.unpriced_ids(runs) = UsageRecord.where(run_id: runs.map(&:id), cost_micros: nil).distinct.pluck(:run_id).to_set

  # Spec's caps: limits.max_cost_usd in micros, nil when the manifest sets none.
  def cost_cap_micros
    cap = package_version.limits["max_cost_usd"]
    cap ? (BigDecimal(cap.to_s) * MICROS).round : nil
  end

  def over_cost_cap?
    cap = cost_cap_micros
    cap.present? && cost_micros > cap
  end

  # The last EVENTS_SHOWN events after `after` (an event id), oldest first.
  def recent_events(after: nil)
    scope = events.reorder(id: :desc).limit(EVENTS_SHOWN)
    scope = scope.where(RunEvent.arel_table[:id].gt(after.to_i)) if after
    scope.to_a.reverse
  end

  # A held call or question (the worker's `held` event): running → suspended, "Waiting for a
  # person". Its timeout stops and its worker slot is freed (Runtime::WorkerConnection). It waits
  # in the Inbox for a Decision, a cancel or a worker restart (interrupted), with no expiry; the
  # team is told on "notifications" (Runtime::Announcer). True when it moved.
  def suspend!(broadcaster: Colmena::Broadcaster)
    now = Time.current
    return false unless self.class.where(id:, status: "running").update_all(status: "suspended", held_at: now, reminded_at: nil, updated_at: now) == 1

    reload
    broadcaster.publish("run:#{id}", {status:})
    broadcaster.publish("runs", {run_id: id})
    broadcaster.publish("inbox", {held: id})
    broadcaster.publish("notifications", {held: id})
    true
  end

  # The held event the run waits on: the last `held` one while suspended, else nil.
  # The tools that failed in this run, by name: a "done" run can still have lost a step.
  def failed_tools = RunEvent.failed_tools([id]).fetch(id, [])

  def pending_hold = suspended? ? events.where(kind: "held").reorder(id: :desc).first : nil

  # POST /runs/:id/cancellation, and the runtime's limits (reason timeout or max_cost, by nil).
  # Queued: cancelled at once. Running or suspended: cancelling, and the version's worker is told
  # on "worker:<version_id>". False for any other status (it already finished, or cancelling).
  def cancel!(by:, reason: "user", broadcaster: Colmena::Broadcaster)
    now = Time.current
    marks = {cancel_requested_at: now, cancel_requested_by_id: by&.id, cancel_reason: reason, updated_at: now}
    if self.class.where(id:, status: "queued").update_all(status: "cancelled", finished_at: now, **marks) == 1
      reload
      record_event!("cancelled", cancelled_payload, broadcaster:)
      broadcaster.publish("runs", {run_id: id})
      return true
    end
    return false unless self.class.where(id:, status: %w[running suspended]).update_all(status: "cancelling", **marks) == 1

    reload
    broadcaster.publish("worker:#{package_version_id}", {cancel: id})
    broadcaster.publish("run:#{id}", {status:})
    broadcaster.publish("inbox", {cancelled: id})
    true
  end

  # POST /runs/:id/retries: a new run of the package's current active version with the same
  # input. The new run, or false (not failed/interrupted/cancelled, purged, or nothing active).
  def retry!(by:, broadcaster: Colmena::Broadcaster)
    return false unless retryable? && !purged?

    active = package.reload.active_version
    return false unless active

    self.class.start!(version: active, payload:, started_by: by, source: "retry", retry_of: self, trusted_input:, broadcaster:)
  end

  # A step of the run: a RunEvent, announced on "run:<id>".
  def record_event!(kind, payload = {}, at: Time.current, broadcaster: Colmena::Broadcaster)
    event = events.create!(kind:, payload:, occurred_at: at)
    broadcaster.publish("run:#{id}", {event_id: event.id})
    event
  end

  # A line of the (redacted) conversation; a repeated position is ignored.
  def record_message!(position:, role:, content:, tool_name: nil)
    messages.create!(position:, role:, content:, tool_name:)
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    nil
  end

  # A worker's usage line: a UsageRecord and the run's running totals in one transaction (the
  # totals are added in SQL, never from memory), then reloaded.
  def record_usage!(usage, broadcaster: Colmena::Broadcaster)
    record = UsageRecord.from_worker(self, usage)
    transaction do
      record.save!
      self.class.update_counters(id, input_tokens: record.input_tokens, output_tokens: record.output_tokens, cost_micros: record.cost_micros.to_i)
      self.class.where(id:, provider: nil).update_all(provider: record.provider, model: record.model)
    end
    reload
    broadcaster.publish("run:#{id}", {usage: true})
  end

  # The run's end: from running, cancelling or suspended to `status`, then the result and error
  # (encrypted, so saved through the model) and the terminal event. For a done run, its staged
  # memory writes (AgentMemory::Staged) are applied in the same transaction, decided on the
  # database's values (rule 18): over a limit they are rolled back, the run still finishes done
  # and a memory_dropped event names the limit (#memory_dropped). Any other status never applies
  # them. Before the terminal event, a step names the keys: memory_saved when they were applied,
  # memory_discarded when a failed or cancelled run drops them (key names only, never values).
  # A done run of a trigger with a delivery URL gets its pending OutputDelivery in the same
  # transaction, and Runtime::OutputSender is woken on "deliveries"; no other status sends.
  # False when another path finished it first.
  def finish!(status, result: nil, error: nil, memory_writes: nil, broadcaster: Colmena::Broadcaster)
    now = Time.current
    @memory_dropped = nil
    finished = transaction do
      next false unless (status = finish_row(status, now))

      reload
      update!(result:, error_message: error.presence&.to_s&.slice(0, 2000))
      if status == "done" && memory_writes && !memory_writes.empty?
        @memory_dropped = AgentMemory.commit!(package_id:, writes: memory_writes, run_id: id, now:)
      end
      delivering = status == "done" && trigger&.delivery_url.present?
      OutputDelivery.enqueue!(self, now:) if delivering
      delivering ? :delivering : true
    end
    return false unless finished

    memory_event(status, memory_writes)&.then { |kind, payload| record_event!(kind, payload, at: now, broadcaster:) }
    terminal_event(status, error)&.then { |kind, payload| record_event!(kind, payload, at: now, broadcaster:) }
    broadcaster.publish("run:#{id}", {status:})
    broadcaster.publish("runs", {run_id: id})
    broadcaster.publish("inbox", {finished: id})
    count_for_trigger(status, broadcaster:) if trigger_id
    broadcaster.publish("notifications", {run_failed: id}) if FAILURES.include?(status)
    broadcaster.publish("deliveries", {run_id: id}) if finished == :delivering
    true
  end

  # Moves the row out of IN_WORKER in one conditional UPDATE; answers the status it got, or nil
  # when the run had already finished. A done from a run being cancelled (a user, a timeout or
  # max_cost asked first) lands as cancelled, so its memory writes and output delivery never happen.
  private def finish_row(status, now)
    moved = ->(from, to) { self.class.where(id:, status: from).update_all(status: to, finished_at: now, updated_at: now) == 1 }
    return "cancelled" if status == "done" && moved.call("cancelling", "cancelled")

    status if moved.call(IN_WORKER, status)
  end

  # GET /runs/:id/outputs/:name and the API's: the saved file named `name`, with a
  # run.output_downloaded audit event naming it (never its content) for `by`. Nil for an unknown
  # name, or once retention purged the run.
  def download_output!(name, by:)
    return if purged? || !RunOutput.valid_name?(name)

    output = outputs.find_by(name:) or return
    AuditEvent.record!(actor: by, action: "run.output_downloaded", subject: self, data: {name:})
    output
  end

  # The limit ("keys" or "bytes") that dropped the memory writes of the last #finish!, else nil.
  attr_reader :memory_dropped

  # The run read a memory entry an untrusted run wrote, or listed its key for the model
  # (`listing: true`, the memory_keys tool): from here on its input is untrusted (trusted_input
  # false, the one record of it; a retry keeps it). Decided on the database's value, so the
  # memory_tainted event is written once. True when it moved.
  def taint!(key:, listing: false, broadcaster: Colmena::Broadcaster)
    now = Time.current
    return false unless self.class.where(id:, trusted_input: true).update_all(trusted_input: false, updated_at: now) == 1

    reload
    data = {"key" => key.to_s}
    data["listing"] = true if listing
    record_event!("memory_tainted", data, at: now, broadcaster:)
    broadcaster.publish("runs", {run_id: id})
    broadcaster.publish("inbox", {tainted: id})
    true
  end

  private

  # A trigger's failure streak: failed and interrupted add one (decided on the database's value,
  # so the threshold is announced once), done resets it, cancelled leaves it.
  def count_for_trigger(status, broadcaster:)
    if FAILURES.include?(status)
      failures = trigger&.count_up!(:consecutive_failures)
      broadcaster.publish("notifications", {trigger_failing: trigger_id}) if failures == Trigger::FAILING_AT
    elsif status == "done"
      Trigger.where(id: trigger_id).update_all(consecutive_failures: 0)
    end
  end

  # The step that names a run's staged memory keys: saved (done), dropped over a limit (done) or
  # discarded (failed, cancelled). An interrupted run's writes are already gone: nothing.
  def memory_event(status, writes)
    return if writes.nil? || writes.empty?

    keys = (writes.puts.keys + writes.deletes).sort
    case status
    when "done"
      @memory_dropped ? ["memory_dropped", {"limit" => @memory_dropped, "keys" => keys}] : ["memory_saved", {"saved" => writes.puts.keys.sort, "deleted" => writes.deletes.sort}]
    when "failed", "cancelled" then ["memory_discarded", {"keys" => keys}]
    end
  end

  def cancelled_payload = {"reason" => cancel_reason, "by" => cancel_requested_by&.name}.compact

  # A cancelled run's own event says who asked; a limit already wrote its `limit` event.
  def terminal_event(status, error)
    case status
    when "done" then ["finished", {}]
    when "failed" then ["failed", {"error" => error.to_s[0, 200]}]
    when "interrupted" then ["interrupted", {}]
    when "cancelled" then (cancel_reason == "user" || cancel_reason.nil?) ? ["cancelled", cancelled_payload] : nil
    end
  end
end
