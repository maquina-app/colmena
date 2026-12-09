# frozen_string_literal: true

require_relative "../../lib/colmena/broadcaster"

# What a person decided about a held run: approve, approve always (MCP tools only), decline with
# an optional reason the agent sees, or answer the agent's question. Immutable, one per held event
# (unique run_event_id), and only while the run is suspended on that event: the race between two
# deciders, or a decider and a cancel, is settled in the database (memory #4561 rule 18).
class Decision < ActiveRecord::Base
  KINDS = %w[approve approve_always decline answer].freeze
  # The kinds each hold (the held event's `awaiting`) can take.
  KINDS_FOR = {"approval" => %w[approve approve_always decline], "input" => %w[answer]}.freeze
  AUDIT_ACTIONS = {"approve" => "decision.approved", "approve_always" => "decision.approved_always",
                   "decline" => "decision.declined", "answer" => "decision.answered"}.freeze
  MAX_REASON = 500
  MAX_ANSWER = 4000
  # Control characters other than newline and tab.
  HIDDEN = /[\p{Cc}&&[^\n\t]]/

  # The run is no longer waiting on that held event: someone decided it, or it was cancelled.
  # Carries the earlier decision when there is one.
  class AlreadyDecided < StandardError
    attr_reader :decision

    def initialize(decision = nil)
      @decision = decision
      super("already decided")
    end
  end

  belongs_to :run
  belongs_to :user
  # Optional: retention purges a finished run's events; the decision stays.
  belongs_to :held_event, class_name: "RunEvent", foreign_key: :run_event_id, optional: true

  encrypts :reason
  encrypts :answer

  validates :kind, inclusion: {in: KINDS}
  validates :reason, length: {maximum: MAX_REASON}
  validates :answer, presence: true, length: {maximum: MAX_ANSWER}, if: -> { kind == "answer" }
  validate :kind_fits_the_hold
  validate :visible_text

  before_validation do
    self.reason = reason.to_s.gsub("\r\n", "\n").strip.presence
    self.answer = answer.to_s.gsub("\r\n", "\n").strip.presence
  end

  scope :since, ->(time) { where(decided_at: time..) }

  # POST /runs/:id/decisions. Raises ActiveRecord::RecordInvalid (nothing written) or
  # AlreadyDecided. After the commit the worker is told to resume; a resume nobody receives (no
  # worker connected) finishes the run interrupted, so it never sits running with no worker.
  def self.record!(run:, user:, kind:, held_event_id:, reason: nil, answer: nil, broadcaster: Colmena::Broadcaster)
    decision = transaction do
      hold = run.reload.pending_hold
      raise AlreadyDecided.new(run.decisions.last) unless hold && hold.id == Colmena.integer_param(held_event_id)

      now = Time.current
      decision = create!(run:, user:, kind: kind.to_s, held_event: hold, tool: hold.data["tool"].to_s.presence || "—",
        reason: (reason if kind.to_s == "decline"), answer: (answer if kind.to_s == "answer"), decided_at: now)
      StandingApproval.grant!(decision) if decision.approve_always?
      AuditEvent.record!(actor: user, action: AUDIT_ACTIONS.fetch(decision.kind), subject: decision, data: {run_id: run.id, tool: decision.tool})
      resumed = Run.suspended.where(id: run.id).update_all(status: "running", held_at: nil, updated_at: now) == 1
      raise AlreadyDecided.new(run.decisions.last) unless resumed

      run.events.create!(kind: "decided", payload: {"decision_id" => decision.id}, occurred_at: now)
      decision
    rescue ActiveRecord::RecordNotUnique
      raise AlreadyDecided.new(run.decisions.reload.last)
    end
    decision.announce(broadcaster)
    decision
  end

  def approve_always? = kind == "approve_always"

  # What the worker's `resume` carries.
  def resume_input
    case kind
    when "approve" then {approved: true}
    when "approve_always" then {approved: true, remember: true}
    when "decline" then reason.present? ? {approved: false, note: reason} : {approved: false}
    else {answers: {held_event&.data.to_h["key"].to_s => answer}}
    end
  end

  def announce(broadcaster)
    delivered = broadcaster.publish("worker:#{run.package_version_id}", {resume: run.id, input: resume_input})
    run.reload.finish!("interrupted", broadcaster:) if delivered.zero?
    broadcaster.publish("inbox", {decided: run.id})
    broadcaster.publish("runs", {run_id: run.id})
    broadcaster.publish("run:#{run.id}", {status: run.status})
  end

  private

  def kind_fits_the_hold
    data = held_event&.data.to_h
    allowed = KINDS_FOR.fetch(data["awaiting"].to_s, KINDS_FOR["approval"])
    return errors.add(:kind, :inclusion) unless allowed.include?(kind)

    errors.add(:kind, :approve_always_mcp_only) if approve_always? && (data["capability"] != "mcp" || !StandingApproval.key_for(data["tool"]).match?(StandingApproval::KEY))
  end

  def visible_text
    errors.add(:reason, :hidden_characters) if reason.to_s.match?(HIDDEN)
    errors.add(:answer, :hidden_characters) if answer.to_s.match?(HIDDEN)
  end
end
