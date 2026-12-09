# frozen_string_literal: true

# One request to a webhook trigger: its status, when it came, the sender's delivery id (accepted
# rows only) and the run it started. Never its headers or body. Pruned hourly (#prune!).
class Delivery < ActiveRecord::Base
  STATUSES = %w[accepted duplicate bad_signature expired token_expired too_large invalid_body invalid_delivery_id idempotency_key_required
    schema_mismatch no_active_version].freeze
  HTTP_STATUS = {"accepted" => 202, "duplicate" => 200, "bad_signature" => 401, "expired" => 401, "token_expired" => 401, "too_large" => 413,
                 "invalid_body" => 400, "invalid_delivery_id" => 400, "idempotency_key_required" => 400, "schema_mismatch" => 422,
                 "no_active_version" => 409}.freeze
  # Rejections of a request that didn't prove it holds a working secret: what
  # Colmena::HookRejections counts per address.
  UNSIGNED = %w[bad_signature expired token_expired too_large].freeze
  # The JSON a rejection answers; the rest answer an empty body.
  ERROR_BODY = %w[invalid_body invalid_delivery_id idempotency_key_required token_expired no_active_version].index_with { {"error" => it} }.freeze
  # The status dot per status in the deliveries panel; the rest are failed, and nil is a muted word.
  VARIANTS = {"accepted" => "done", "duplicate" => nil, "no_active_version" => "off"}.freeze
  MAX_SENDER_ID = 255
  REJECTED_DAYS = 7
  ACCEPTED_DAYS = 30

  belongs_to :trigger
  belongs_to :run, optional: true

  enum :status, STATUSES.index_by(&:itself), validate: true

  # A sender's delivery id we keep: a printable string up to MAX_SENDER_ID characters. Nil passes
  # only when not required (bearer without Idempotency-Key: deduplicated on its body instead).
  def self.valid_sender_id?(id, required:)
    return !required if id.nil?

    id.is_a?(String) && id.length.between?(1, MAX_SENDER_ID) && id.match?(/\A[[:graph:]]+\z/)
  end

  # Rejected and duplicate rows after REJECTED_DAYS, accepted ones after ACCEPTED_DAYS except
  # each trigger's newest accepted row (Run now replays it). A signature with no timestamp
  # (Trigger::Verifier::UNTIMED) never expires, so those rows keep only their signature_digest:
  # a captured request replayed later is still a duplicate, and the sender id is free again. A
  # bearer row's digest is its body's, a duplicate only for Trigger::REPEAT_WINDOW: pruned as usual.
  # Returns how many were deleted.
  def self.prune!(now: Time.current)
    newest = accepted.group(:trigger_id).select("MAX(id)")
    stale = accepted.where(received_at: ...(now - ACCEPTED_DAYS.days)).where.not(id: newest)
    kept = stale.where.not(signature_digest: nil).where(trigger_id: Trigger.where(verifier: Trigger::Verifier::UNTIMED).select(:id))
    kept.where.not(delivery_id: nil).update_all(delivery_id: nil, run_id: nil)
    where.not(status: "accepted").where(received_at: ...(now - REJECTED_DAYS.days)).delete_all +
      stale.where.not(id: kept.select(:id)).delete_all
  end

  # Frees a bearer body digest for the unique index, on accepted rows received before `before`
  # only: a row inside the window keeps it, so a concurrent repeat raises RecordNotUnique and is
  # answered as a duplicate.
  def self.release_digest(signature_digest, before:)
    accepted.where(signature_digest:, received_at: ...before).update_all(signature_digest: nil)
  end

  # Each trigger's newest delivery, by trigger id (one indexed query for the list).
  # The ids of `triggers` whose newest accepted delivery has a run with its input still there: what
  # Run now can replay (Trigger#last_delivered_run, for a whole list in two queries).
  def self.replayable_trigger_ids(triggers)
    newest = where(trigger_id: triggers.map(&:id), status: "accepted").where.not(run_id: nil).group(:trigger_id).select("MAX(id)")
    where(id: newest).joins(:run).where(runs: {content_purged_at: nil}).pluck(:trigger_id).to_set
  end

  def self.latest_for(triggers) = where(id: where(trigger_id: triggers.map(&:id)).group(:trigger_id).select("MAX(id)")).index_by(&:trigger_id)

  # The status dot's variant (nil: a muted word, for duplicates).
  def variant = VARIANTS.fetch(status, "failed")
end
