# frozen_string_literal: true

require "fugit"
require "json"
require "securerandom"
require_relative "../../lib/colmena/broadcaster"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/public_address"

# Starts a package's active version on a cron schedule (in the trigger's own zone) or from a
# signed webhook (POST /hooks/:slug). The version is read when it fires, never stored. A
# webhook's signing secret is a Secret (scope "webhook"); its input is untrusted unless the
# maintainer says otherwise, and that flag travels with each run (Run#trusted_input).
# Either kind may send each done run's result and files to a "Send outputs to" URL
# (OutputDelivery), signed with its own delivery secret (Secret scope "delivery", never the
# incoming one); the URL is encrypted and shown only as its hint.
class Trigger < ActiveRecord::Base
  include Counted

  KINDS = %w[schedule webhook].freeze
  OVERLAPS = %w[skip queue].freeze
  VERIFIERS = %w[colmena github stripe linear bearer].freeze
  SLUG_PREFIXES = {"colmena" => "col", "github" => "gh", "stripe" => "str", "linear" => "lin", "bearer" => "brr"}.freeze
  # These senders sign with a secret they issue: it is pasted on create. The rest get ours.
  PASTED = %w[stripe linear].freeze
  SECRET_PREFIX = "col_whsec_"
  DELIVERY_SECRET_PREFIX = "col_dlsec_"
  MAX_DELIVERY_URL = 2048
  HIDDEN = /[\p{Cc}\p{Cf}]/
  # A trigger's deliveries failing this many times in a row tell the team once.
  DELIVERY_FAILING_AT = 3
  NAME_FORMAT = /\A[a-z0-9-]+\z/
  MAX_NAME = 60
  MAX_CRON = 100
  MAX_BODY = 1024 * 1024
  FAILING_AT = 3
  PER_PAGE = 50
  DELIVERIES_SHOWN = 20
  # Runs in an edit page's "Recent runs".
  RUNS_SHOWN = 5
  # A run of the trigger in one of these is still going: overlap "skip" starts nothing.
  BUSY = %w[queued running suspended cancelling].freeze
  # The editable fields recorded in trigger.updated's `changed` list.
  EDITABLE = %w[name package_id cron time_zone input overlap trusted_input require_idempotency_key delivery_url].freeze
  # A bearer token signs nothing: a new or replaced one stops working after this.
  TOKEN_LIFETIME = 90.days
  # A bearer request without Idempotency-Key repeating an accepted body this recently is a duplicate.
  REPEAT_WINDOW = 10.minutes

  # What POST /hooks/:slug answers: the HTTP status, the JSON body (nil: empty), the run it
  # started and the Delivery it recorded.
  Reception = Data.define(:status, :body, :run, :delivery)

  belongs_to :package
  belongs_to :secret, optional: true
  belongs_to :delivery_secret, class_name: "Secret", optional: true
  belongs_to :created_by, class_name: "User"
  belongs_to :paused_by, class_name: "User", optional: true
  has_many :deliveries, -> { order(id: :desc) }, dependent: :delete_all
  has_many :runs, dependent: nil # runs.trigger_id is nullified by its foreign key
  has_many :output_deliveries, dependent: nil # nullified by its foreign key, like runs

  # serialize first: encryption wraps the JSON text, as on Run#payload.
  serialize :input, coder: JSON
  encrypts :input
  encrypts :delivery_url

  # The input field's text (schedule) and a pasted signing secret (stripe, linear), from the form.
  attr_writer :input_text
  attr_accessor :secret_value
  # A secret Colmena generated in this request: shown once, through the flash.
  attr_reader :revealed_secret
  # A delivery secret generated in this request (the first URL saved, or Replace): shown once.
  attr_reader :revealed_delivery_secret
  # Resolves the delivery URL's host for the public-address check (a test seam).
  attr_writer :resolver
  # Who is saving the form (create_from, update_from): only the owner turns trusted input on.
  attr_accessor :editor

  normalizes :name, with: -> { it.strip }
  normalizes :cron, with: -> { it.squish }

  scope :schedule, -> { where(kind: "schedule") }
  scope :webhook, -> { where(kind: "webhook") }
  scope :active, -> { where(paused_at: nil) }
  # Active bearer triggers whose token was made before tokens expired: they keep working, and
  # Doctor and the trigger pages nudge toward a new one (#token_never_expires?).
  scope :never_expiring_tokens, -> { webhook.active.where(verifier: "bearer", secret_expires_at: nil).where.not(secret_id: nil) }

  validates :name, presence: true, length: {maximum: MAX_NAME}, uniqueness: true
  validates :name, format: {with: NAME_FORMAT}, allow_blank: true
  # Standalone ActiveRecord does not require a belongs_to: an unknown agent is a form error.
  validates :package, presence: true
  validate :package_runnable, if: -> { new_record? || will_save_change_to_package_id? }
  validates :kind, inclusion: {in: KINDS}
  validates :overlap, inclusion: {in: OVERLAPS}
  validates :time_zone, inclusion: {in: ->(_) { User::TIME_ZONES }}, if: :schedule?
  validate :cron_is_valid, if: :schedule?
  validate :input_is_valid, if: :schedule?
  validates :verifier, inclusion: {in: VERIFIERS}, if: :webhook?
  validate :pasted_secret_given, on: :create, if: :webhook?
  validate :delivery_url_is_public_https
  validate :trust_raised_by_owner, if: :webhook?

  before_validation :generate_slug, on: :create, if: :webhook?
  before_save :schedule_next_fire, if: :schedule?
  before_save { self.delivery_url_hint = NotificationSetting.hint(delivery_url) if will_save_change_to_delivery_url? }

  # Exactly five space-separated fields that fugit parses, with no zone or shortcut of its own.
  def self.valid_cron?(cron)
    cron = cron.to_s.squish
    return false if cron.length > MAX_CRON || cron.split(" ").size != 5

    parsed = Fugit::Cron.parse(cron)
    parsed.present? && parsed.timezone.nil? && parsed.seconds == [0]
  rescue ArgumentError
    false
  end

  # {package_id => ["schedule", "webhook"]} for the agents list's "Se activa" column.
  def self.kinds_by_package(packages)
    where(package_id: packages.map(&:id)).distinct.pluck(:package_id, :kind).group_by(&:first).transform_values { it.map(&:last) }
  end

  # The unpaused webhook trigger at /hooks/:slug, else nil (404).
  def self.receiving(slug) = webhook.active.includes(:secret, :package).find_by(slug: slug.to_s)

  # POST /triggers: a new trigger from the form, with its secret and trigger.created. Returns it,
  # unsaved with errors when invalid.
  def self.create_from(params, by:)
    trigger = new(created_by: by, kind: params["kind"].to_s, editor: by)
    trigger.assign_form(params)
    transaction do
      next unless trigger.save

      trigger.store_secret!(by:)
      trigger.sync_delivery_secret!(by:)
      AuditEvent.record!(actor: by, action: "trigger.created", subject: trigger, data: {name: trigger.name, kind: trigger.kind})
    end
    trigger
  rescue ActiveRecord::RecordNotUnique # the same name saved by a concurrent request
    trigger.errors.add(:name, :taken)
    trigger
  end

  def schedule? = kind == "schedule"

  def webhook? = kind == "webhook"

  def paused? = paused_at.present?

  def failing? = consecutive_failures >= FAILING_AT

  # The last DELIVERY_FAILING_AT deliveries to the "Send outputs to" URL all failed.
  def delivery_failing? = consecutive_delivery_failures >= DELIVERY_FAILING_AT

  # It still has a URL to send to, and the last deliveries there failed: what the list shows.
  def outputs_failing? = delivery_url.present? && delivery_failing?

  def pasted_secret? = PASTED.include?(verifier)

  # Its secret is a token sent as is, not a key that signs.
  def bearer? = verifier == "bearer"

  def to_param = id.to_s

  # [status variant, label key under triggers.status].
  def status
    if paused? then %w[off paused]
    elsif secret_expired? then %w[failed token_expired]
    elsif failing? then %w[failed failing]
    elsif outputs_failing? then %w[failed delivery_failing]
    else %w[done on_state]
    end
  end

  def input_text = @input_text || (input.present? ? JSON.pretty_generate(input) : "")

  # The form's fields for this kind; kind and verifier are set on create only.
  def assign_form(params)
    params = params.to_h
    self.name = params["name"].to_s
    self.package = Package.find_by(id: params["package_id"].to_s) if params.key?("package_id")
    if schedule?
      self.cron = params["cron"].to_s
      self.time_zone = params["time_zone"].to_s
      self.input_text = params["input"].to_s
      self.overlap = params["overlap"].presence || "skip"
      self.trusted_input = true
    elsif webhook?
      self.verifier = params["verifier"].to_s if new_record?
      self.secret_value = params["secret"].to_s if new_record?
      self.trusted_input = params["trusted_input"] == "1"
      # On unless the form says otherwise: the field is a hidden 0 before the checkbox.
      self.require_idempotency_key = bearer? && (params.key?("require_idempotency_key") ? params["require_idempotency_key"] == "1" : new_record?)
    end
    assign_delivery_url(params)
  end

  # "Send outputs to": a blank field keeps the stored URL, remove_delivery_url=1 clears it.
  def assign_delivery_url(params)
    url = params["delivery_url"].to_s.strip
    if params["remove_delivery_url"] == "1" then self.delivery_url = nil
    elsif url.present? then self.delivery_url = url
    end
  end

  # PATCH /triggers/:id: recorded as trigger.updated with the changed fields. False with errors.
  def update_from(params, by:)
    self.editor = by
    assign_form(params)
    return false unless valid? # input is parsed into place by validation

    changed_fields = changed & EDITABLE
    data = {name:, changed: changed_fields}
    # Only the hint (host and first path segment), never the URL.
    data[:delivery_url_hint] = NotificationSetting.hint(delivery_url) if changed_fields.include?("delivery_url")

    transaction do
      save!
      sync_delivery_secret!(by:)
      AuditEvent.record!(actor: by, action: "trigger.updated", subject: self, data:)
    end
    true
  rescue ActiveRecord::RecordNotUnique
    errors.add(:name, :taken)
    false
  end

  # Saves the signing secret after create (its name needs the id): generated for colmena, github
  # and bearer (kept in #revealed_secret to show once), the pasted one for stripe and linear. A
  # bearer token expires after TOKEN_LIFETIME.
  def store_secret!(by:)
    return unless webhook?

    value = pasted_secret? ? secret_value.to_s : (@revealed_secret = self.class.generate_secret)
    update_columns(secret_id: Secret.store_for!(self, scope: "webhook", value:, by:).id, secret_expires_at: token_expiry)
  end

  # POST /triggers/:id/secret: a new generated value (in #revealed_secret) or the pasted one,
  # through Secret#replace! (secret.replaced); a new bearer token gets a new TOKEN_LIFETIME. False
  # with errors on the secret.
  def replace_secret!(value, by:)
    value = pasted_secret? ? value.to_s : (@revealed_secret = self.class.generate_secret)
    secret.replace!(value, by:).tap { update_column(:secret_expires_at, token_expiry) if it }
  end

  # Its bearer token is past secret_expires_at (tokens made before expiry existed have none).
  def secret_expired?(now = Time.current) = secret_expires_at.present? && secret_expires_at <= now

  # A bearer token made before tokens expired: it has no secret_expires_at until replaced.
  def token_never_expires? = bearer? && secret_id.present? && secret_expires_at.nil?

  def self.generate_secret = "#{SECRET_PREFIX}#{SecureRandom.base58(32)}"

  def self.generate_delivery_secret = "#{DELIVERY_SECRET_PREFIX}#{SecureRandom.base58(32)}"

  # After a save: the first URL gets a generated delivery secret (in #revealed_delivery_secret,
  # shown once); clearing the URL removes it (secret.deleted).
  def sync_delivery_secret!(by:)
    if delivery_url.present? && !delivery_secret
      @revealed_delivery_secret = self.class.generate_delivery_secret
      update_column(:delivery_secret_id, Secret.store_for!(self, scope: "delivery", value: @revealed_delivery_secret, by:).id)
    elsif delivery_url.blank? && (stored = delivery_secret)
      update_column(:delivery_secret_id, nil)
      self.delivery_secret = nil
      stored.remove!(by:)
    end
  end

  # POST /triggers/:id/delivery_secret: a new generated value (in #revealed_delivery_secret)
  # through Secret#replace! (secret.replaced). False when there is no URL, so no secret.
  def replace_delivery_secret!(by:)
    return false unless delivery_url.present? && delivery_secret

    @revealed_delivery_secret = self.class.generate_delivery_secret
    delivery_secret.replace!(@revealed_delivery_secret, by:)
  end

  # PUT /triggers/:id/pause.
  def pause!(by:)
    transaction do
      update!(paused_at: Time.current, paused_by: by)
      AuditEvent.record!(actor: by, action: "trigger.paused", subject: self, data: {name:})
    end
  end

  # DELETE /triggers/:id/pause: on again, with a clean failure count and, for a schedule, the next
  # time after now (no catch-up for paused time: every save recomputes it).
  def resume!(by:)
    transaction do
      self.paused_at = nil
      self.paused_by = nil
      self.consecutive_failures = 0
      save!
      AuditEvent.record!(actor: by, action: "trigger.resumed", subject: self, data: {name:})
    end
  end

  # DELETE /triggers/:id: the trigger, its deliveries and its secrets. Its runs stay, unlinked,
  # and a pending output delivery ends dropped (its trigger_id is nullified).
  def remove!(by:)
    transaction do
      stored = [secret, delivery_secret]
      destroy!
      stored.compact.each(&:destroy!)
      AuditEvent.record!(actor: by, action: "trigger.deleted", subject: self, data: {name:})
    end
  end

  # The next fire after `time`, as UTC, computed by fugit in the trigger's own zone. fugit runs
  # a cron in the zone written at the end of its string (test/verify/VERIFICATION.md, Triggers),
  # and gives a repeated wall time twice when clocks fall back: the second is skipped.
  def next_after(time)
    cron_in_zone = Fugit::Cron.parse("#{cron} #{time_zone}")
    following = cron_in_zone.next_time(time).to_t
    following = cron_in_zone.next_time(following).to_t if wall_minute(following) == wall_minute(time)
    following.utc
  end

  # The next `count` fire times after `time`, as UTC.
  def upcoming(count, from: Time.current)
    count.times.each_with_object([]) { |_, times| times << next_after(times.last || from) }
  end

  # The cron scheduler's fire: claims this slot with one conditional UPDATE (the next time is
  # computed from now, so a slot missed during downtime fires once), then starts a run unless
  # overlap "skip" finds one still going or nothing is active. False when someone else claimed it.
  def fire!(now: Time.current, broadcaster: Colmena::Broadcaster, log: Colmena::Log.new)
    seen = next_fire_at
    claimed = self.class.where(id:, next_fire_at: seen, paused_at: nil)
      .update_all(next_fire_at: next_after(now), last_fired_at: now, updated_at: now) == 1
    return false unless claimed

    reload
    if overlap == "skip" && runs.where(status: BUSY).exists?
      log.info("trigger.skipped", trigger_id: id)
    elsif (active = package.active_version)
      run = Run.start!(version: active, payload: input || {}, started_by: nil, source: "schedule", trigger: self, trusted_input: true, broadcaster:)
      log.info("trigger.fired", trigger_id: id, run_id: run.id)
    else
      log.info("trigger.no_active_version", trigger_id: id)
    end
    true
  end

  # POST /triggers/:id/runs: a manual run on the active version with this trigger's input. A
  # webhook replays the payload of its newest accepted delivery under the trigger's trust as it
  # is set now, not as it was when the delivery came. The run, or :no_active_version or
  # :no_delivery.
  def run_now!(by:, broadcaster: Colmena::Broadcaster)
    active = package.active_version or return :no_active_version
    return Run.start!(version: active, payload: input || {}, started_by: by, source: "manual", trigger: self, broadcaster:) if schedule?

    delivered = last_delivered_run or return :no_delivery
    Run.start!(version: active, payload: delivered.payload, started_by: by, source: "manual", trigger: self,
      trusted_input:, broadcaster:)
  end

  # The run behind the newest accepted delivery; nil when none, or its payload was purged.
  def last_delivered_run
    run = deliveries.where(status: "accepted").where.not(run_id: nil).first&.run
    run unless run.nil? || run.purged?
  end

  # The newest output delivery that failed for good: what "Send outputs to" says went wrong.
  def last_failed_delivery = output_deliveries.where(status: "failed").order(id: :desc).first

  # The newest RUNS_SHOWN runs it started, for the edit page's side panel.
  def recent_runs = runs.order(created_at: :desc, id: :desc).limit(RUNS_SHOWN)

  # The newest DELIVERIES_SHOWN deliveries with their runs.
  def recent_deliveries = deliveries.includes(:run).limit(DELIVERIES_SHOWN)

  # POST /hooks/:slug after the size check: verifies, records the Delivery and starts the run.
  # The rejection order is the spec's: signature (then a bearer token's expiry), timestamp, body
  # and delivery id, active version, input schema, duplicate. A rejected delivery keeps status
  # and time only. A bearer request with no Idempotency-Key (when the trigger allows that) is
  # deduplicated on its body for REPEAT_WINDOW.
  def receive(headers:, body:, now: Time.current, broadcaster: Colmena::Broadcaster)
    check = Verifier.check(verifier, secret: secret&.value.to_s, headers:, body:, now:)
    return reject(check.problem, now:) if check.problem
    return reject("token_expired", now:) if secret_expired?(now)

    payload = parse_object(body)
    delivery_id = (verifier == "stripe") ? payload&.dig("id") : check.delivery_id
    return reject("invalid_body", now:) unless payload
    return reject("idempotency_key_required", now:) if delivery_id.nil? && bearer? && require_idempotency_key
    return reject("invalid_delivery_id", now:) unless Delivery.valid_sender_id?(delivery_id, required: !bearer?)

    active = package.active_version or return reject("no_active_version", now:)
    if (pointer = active.input_schema_error(payload))
      return reject("schema_mismatch", now:, body: {"error" => "schema", "pointer" => pointer})
    end

    digest = check.signature_digest || (Verifier.body_digest(body) if bearer? && delivery_id.nil?)
    accept(active, payload, delivery_id, digest, now:, broadcaster:)
  end

  # A rejected request: one body-less Delivery and the answer for its status.
  def reject(status, now: Time.current, body: nil)
    delivery = deliveries.create!(status:, received_at: now)
    Reception.new(status: Delivery::HTTP_STATUS.fetch(status), body: body || Delivery::ERROR_BODY[status], run: nil, delivery:)
  end

  private

  # A duplicate is the same sender delivery id, or the same signature under a new id: a captured
  # request replayed (the id header isn't signed). Bearer signs nothing, so its id counts, and
  # without one its body digest (Verifier.body_digest) within REPEAT_WINDOW.
  def accept(active, payload, delivery_id, signature_digest, now:, broadcaster:)
    original = accepted_before(delivery_id, signature_digest, now:)
    return duplicate(original, now:) if original

    delivery = transaction do
      # The same body accepted before the window: free the digest for the unique index.
      deliveries.release_digest(signature_digest, before: now - REPEAT_WINDOW) if bearer? && signature_digest
      deliveries.create!(status: "accepted", delivery_id:, signature_digest:, received_at: now).tap do |accepted|
        accepted.update!(run: Run.start!(version: active, payload:, started_by: nil, source: "webhook", trigger: self, trusted_input:, broadcaster:))
      end
    end
    Reception.new(status: 202, body: {"run_id" => delivery.run_id}, run: delivery.run, delivery:)
  rescue ActiveRecord::RecordNotUnique # the same delivery id or signature accepted by a concurrent request
    duplicate(accepted_before(delivery_id, signature_digest, now:), now:)
  end

  def accepted_before(delivery_id, signature_digest, now:)
    (delivery_id && deliveries.accepted.find_by(delivery_id:)) || (signature_digest && same_signature(signature_digest, now:).first)
  end

  def same_signature(signature_digest, now:)
    same = deliveries.accepted.where(signature_digest:)
    bearer? ? same.where(received_at: (now - REPEAT_WINDOW)..) : same
  end

  def duplicate(original, now:)
    delivery = deliveries.create!(status: "duplicate", run_id: original.run_id, received_at: now)
    Reception.new(status: 200, body: {"duplicate" => true, "run_id" => original.run_id}, run: nil, delivery:)
  end

  # Bytes that are not UTF-8 are no JSON document (JSON.parse lets them through, and the run's
  # payload could not be stored).
  def parse_object(body)
    return nil unless body.valid_encoding?

    parsed = JSON.parse(body)
    parsed.is_a?(Hash) ? parsed : nil
  rescue JSON::ParserError, EncodingError
    nil
  end

  def token_expiry = (TOKEN_LIFETIME.from_now if bearer?)

  def wall_minute(time) = time.in_time_zone(time_zone).strftime("%F %H:%M")

  def generate_slug
    self.slug = "#{SLUG_PREFIXES.fetch(verifier, "col")}-#{SecureRandom.hex(5)}"
  end

  def schedule_next_fire
    self.next_fire_at = next_after(Time.current) if self.class.valid_cron?(cron)
  end

  # Trusted input gives whoever holds the webhook's secret the agent's own permissions, so turning
  # it on (on create, or from untrusted) takes the owner, and so does pointing a trusted webhook at
  # another agent (its permissions are what the trust grants); anyone who manages triggers can turn
  # it off.
  def trust_raised_by_owner
    raised = trusted_input && (new_record? || trusted_input_changed?(from: false, to: true) || will_save_change_to_package_id?)
    errors.add(:trusted_input, :trust_owner_only) if raised && !Policy.can?(editor, :trust_webhook_input)
  end

  # The form offers only agents with an active version; a hand-made request must not do more.
  def package_runnable
    errors.add(:package, :agent_not_runnable) if package && !package.runnable?
  end

  def cron_is_valid
    errors.add(:cron, :invalid_cron) unless self.class.valid_cron?(cron)
  end

  # The form's text through Run.parse_input against the active version's input schema. Blank
  # stores nothing (Run now and the scheduler then send {}).
  def input_is_valid
    return unless @input_text

    payload, error, params = Run.parse_input(@input_text, version: package&.active_version)
    if error
      errors.add(:input, I18n.t("runs.input_errors.#{error}", **params))
    else
      self.input = payload.presence
    end
  end

  # https only, at most MAX_DELIVERY_URL characters, no control or format characters, and every
  # address the host resolves to public (checked again at send time: DNS can change).
  def delivery_url_is_public_https
    url = delivery_url
    return if url.blank? || !will_save_change_to_delivery_url?
    return errors.add(:delivery_url, :too_long, count: MAX_DELIVERY_URL) if url.size > MAX_DELIVERY_URL
    return errors.add(:delivery_url, :hidden_characters) if url.match?(HIDDEN)
    return errors.add(:delivery_url, :https_only) unless https?(url)

    problem = Colmena::PublicAddress.check(url, resolver: @resolver || Addrinfo)
    errors.add(:delivery_url, problem, host: URI.parse(url).host) if problem
  end

  def https?(url)
    uri = URI.parse(url)
    uri.is_a?(URI::HTTPS) && uri.host.present?
  rescue URI::InvalidURIError
    false
  end

  def pasted_secret_given
    return unless pasted_secret?

    if secret_value.to_s.strip.empty? then errors.add(:secret_value, :blank)
    elsif secret_value.to_s.strip.length > Secret::MAX_VALUE then errors.add(:secret_value, :too_long, count: Secret::MAX_VALUE)
    end
  end
end

require_relative "trigger/verifier"
