# frozen_string_literal: true

require "base64"
require "json"
require "securerandom"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/webhook"

# "Send outputs to": one signed POST of a done run's result and files to the URL a person set on
# its trigger. Created pending in Run#finish!'s transaction (.enqueue!) and sent by
# Runtime::OutputSender, up to MAX_ATTEMPTS times. Each attempt is claimed with a conditional
# UPDATE on the attempt count (rule 18 in memory #4561), reads the trigger's URL and delivery
# secret as they are at send time, and goes through Colmena::Webhook (https only, a public address
# checked again, no redirects, the response body never read). X-Colmena-Delivery (delivery_id)
# is the same on every attempt so a receiver can dedupe. Neither the URL, the headers nor the
# body is ever logged.
class OutputDelivery < ActiveRecord::Base
  STATUSES = %w[pending delivered failed dropped].freeze
  MAX_ATTEMPTS = 3
  # Seconds before the next attempt, after attempt 1 and after attempt 2.
  BACKOFF = [30, 300].freeze
  MAX_BODY = 15_728_640
  TIMEOUT = 30
  # Seconds for a whole attempt: TIMEOUT bounds each read and write, so a receiver that reads a
  # little at a time would otherwise hold the one sender (and every other delivery) for hours.
  DEADLINE = 120

  belongs_to :run
  belongs_to :trigger, optional: true

  enum :status, STATUSES.index_by(&:itself), validate: true

  # Pending rows whose next attempt is due, oldest first.
  scope :due, ->(now = Time.current) { where(status: "pending", next_attempt_at: ..now).order(:next_attempt_at, :id) }

  # A receiver's answer (or a reason word) that counts as delivered: any 2xx.
  def self.delivered_status?(status) = status.to_s.match?(/\A2\d\d\z/)

  # A done run of a trigger with a delivery URL (call inside the finish transaction).
  def self.enqueue!(run, now: Time.current)
    create!(run:, trigger_id: run.trigger_id, status: "pending", next_attempt_at: now, delivery_id: SecureRandom.uuid)
  end

  # The POST body: the run and every file it saved, base64. Built once per attempt, decrypting
  # each file; never logged.
  def self.body_for(run)
    outputs = run.outputs.order(:name).map { {"name" => it.name, "type" => it.content_type, "content_base64" => Base64.strict_encode64(it.content.to_s)} }
    JSON.generate({"run_id" => run.id, "agent" => run.package.name, "status" => run.status, "result" => run.result, "outputs" => outputs})
  end

  # The signature headers for `body` at `now` with the trigger's delivery secret: the same scheme
  # Colmena checks on incoming webhooks (Trigger::Verifier, "v1=" HMAC of "<ts>.<body>").
  def self.signed_headers(secret, body, delivery_id, now:)
    timestamp = now.to_i.to_s
    {"X-Colmena-Timestamp" => timestamp, "X-Colmena-Signature" => "v1=#{Trigger::Verifier.hmac(secret, "#{timestamp}.#{body}")}",
     "X-Colmena-Delivery" => delivery_id}
  end

  # One attempt, if this row is still due for it: claims it, sends, records the outcome. Answers
  # the attempt's status ("200", "private_address", "too_large", "dropped"…), or nil when another
  # sender claimed it first.
  def attempt!(http: Colmena::Webhook.new(timeout: TIMEOUT, deadline: DEADLINE), now: Time.current, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
    return interrupted!(now:, broadcaster:, log:) if attempts >= MAX_ATTEMPTS
    return unless claim!(now)

    found = Trigger.includes(:delivery_secret).find_by(id: trigger_id)
    url = found&.delivery_url
    secret = found&.delivery_secret&.value
    return drop!(now:, log:) if url.blank? || secret.blank?

    status = post(http, url, secret, now)
    record!(status.to_s, found, now:, broadcaster:, log:)
    status.to_s
  end

  private

  # attempts n → n+1 on a pending row, with the next attempt already scheduled after it (a sender
  # that dies mid-send leaves the row due again later, never twice at once).
  def claim!(now)
    after = BACKOFF.fetch(attempts, BACKOFF.last)
    claimed = self.class.where(id:, status: "pending", attempts:).update_all(attempts: attempts + 1, next_attempt_at: now + after, updated_at: now) == 1
    reload if claimed
    claimed
  end

  def post(http, url, secret, now)
    body = self.class.body_for(run)
    return :too_large if body.bytesize > MAX_BODY

    http.post(url, body, headers: self.class.signed_headers(secret, body, delivery_id, now:))
  rescue # a broken row must not keep a sender busy: the attempt failed, with no detail to leak
    "error"
  end

  # The last attempt was claimed but never recorded (the server stopped mid-send), so the row is
  # due again with no attempt left: it failed, and counts toward the trigger's streak.
  def interrupted!(now:, broadcaster:, log:)
    return unless self.class.where(id:, status: "pending", attempts:).update_all(next_attempt_at: nil, updated_at: now) == 1

    reload
    trigger = Trigger.find_by(id: trigger_id) or return drop!(now:, log:)
    record!("error", trigger, now:, broadcaster:, log:)
    "error"
  end

  # The trigger is gone or its URL was cleared: nothing to send to, and not a failure.
  def drop!(now:, log:)
    update!(status: "dropped", last_status: "dropped", next_attempt_at: nil)
    log.info("delivery.attempted", run_id:, output_delivery_id: id, attempt: attempts, status: "dropped")
    "dropped"
  end

  # A 2xx delivers and resets the trigger's delivery failure streak; anything else fails the
  # attempt, and the last one fails the row, adding one to the streak (announced once, at
  # Trigger::DELIVERY_FAILING_AT, decided on the database's value).
  def record!(status, trigger, now:, broadcaster:, log:)
    delivered = self.class.delivered_status?(status)
    failed = !delivered && attempts >= MAX_ATTEMPTS
    if delivered
      update!(status: "delivered", delivered_at: now, last_status: status, next_attempt_at: nil)
      Trigger.where(id: trigger.id).update_all(consecutive_delivery_failures: 0)
    else
      update!(last_status: status, **(failed ? {status: "failed", next_attempt_at: nil} : {}))
    end
    run.record_event!("output_delivery", {"attempt" => attempts, "status" => status}, at: now, broadcaster:)
    log.info("delivery.attempted", run_id:, output_delivery_id: id, attempt: attempts, status:)
    return unless failed

    broadcaster.publish("notifications", {delivery_failing: trigger.id}) if trigger.count_up!(:consecutive_delivery_failures) == Trigger::DELIVERY_FAILING_AT
  end
end
