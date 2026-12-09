# frozen_string_literal: true

require "uri"
require_relative "../../lib/colmena/log"
require_relative "../../lib/colmena/mailer"
require_relative "../../lib/colmena/public_address"
require_relative "../../lib/colmena/webhook"

# Where the team hears that a run needs a person (Team → Avisos): email to everyone who can
# decide, a Slack and a Teams webhook, and one optional reminder. One row (id 1, CHECK). Webhook
# URLs are encrypted and never shown again: the page shows only their hint. Messages carry the
# agent, the tool and an Inbox link, never arguments, question text, secrets or a link that
# decides (deciding is a CSRF POST, memory #4567).
class NotificationSetting < ActiveRecord::Base
  CHANNELS = %w[slack teams].freeze
  REMINDERS = [30, 120].freeze
  EDITABLE = %w[email_enabled slack_webhook_url teams_webhook_url reminder_minutes notify_failures].freeze
  MAX_URL = 2048
  HIDDEN = /[\p{Cc}\p{Cf}]/
  # The package names its tools: nothing but a plain name reaches Slack, Teams or an email
  # (no <link|text>, no markup, no control characters).
  TOOL_UNSAFE = /[^\w.-]/

  belongs_to :updated_by, class_name: "User", optional: true

  encrypts :slack_webhook_url
  encrypts :teams_webhook_url

  attr_writer :resolver, :mailer

  validates :reminder_minutes, inclusion: {in: REMINDERS}, allow_nil: true
  validate :email_needs_smtp
  validate :webhooks_are_public_https

  before_validation { self.id = 1 if new_record? }
  before_save { CHANNELS.each { |channel| self["#{channel}_webhook_hint"] = self.class.hint(self["#{channel}_webhook_url"]) } }

  # The row, or an unsaved one with everything off.
  def self.current = find_by(id: 1) || new

  # "hooks.slack.com/services/…": the host, the first path segment and an ellipsis.
  def self.hint(url)
    return if url.blank?

    uri = URI.parse(url)
    segment = uri.path.to_s.split("/").reject(&:empty?).first
    [uri.host, segment].compact.join("/") + "/…"
  rescue URI::InvalidURIError
    "…"
  end

  # PATCH /notification_settings. A blank URL keeps the stored one; remove_<channel>=1 ("Quitar")
  # clears it. Records notifications.updated with the changed key names. False with errors.
  def update_by(params, by:, resolver: Addrinfo, mailer: Colmena::Mailer.default)
    changed_keys = assign_form(params, resolver:, mailer:)
    return false unless valid?

    transaction do
      self.updated_by = by
      save!
      AuditEvent.record!(actor: by, action: "notifications.updated", subject: nil, data: {changed: changed_keys})
    end
    true
  end

  # PATCH /notification_settings with test=1 ("Enviar aviso de prueba"): checks the form as typed,
  # as update_by does (the private-address check included), and sends one test message per channel
  # it enables, saving nothing. Nil with errors; otherwise the channels that failed.
  def test_by(params, by:, resolver: Addrinfo, mailer: Colmena::Mailer.default, http: Colmena::Webhook.new, log: Colmena::Log.new)
    assign_form(params, resolver:, mailer:)
    send_test(by:, http:, mailer:, log:) if valid?
  end

  # The form's values onto this record, unsaved. Answers the editable keys that changed.
  private def assign_form(params, resolver:, mailer:)
    self.resolver = resolver
    self.mailer = mailer
    params = params.to_h
    self.email_enabled = params["email_enabled"] == "1" if params.key?("email_enabled")
    self.notify_failures = params["notify_failures"] == "1" if params.key?("notify_failures")
    self.reminder_minutes = params["reminder_minutes"].presence&.then { Colmena.integer_param(it, digits: 9) || -1 }
    CHANNELS.each do |channel|
      url = params["#{channel}_webhook_url"].to_s.strip
      if params["remove_#{channel}"] == "1" then self["#{channel}_webhook_url"] = nil
      elsif url.present? then self["#{channel}_webhook_url"] = url
      end
    end
    changed & EDITABLE
  end

  def webhook_url(channel) = self["#{channel}_webhook_url"]

  def webhook_hint(channel) = self["#{channel}_webhook_hint"]

  # The channels that would send: email when enabled, each webhook with a URL.
  def enabled_channels = (email_enabled? ? ["email"] : []) + CHANNELS.select { webhook_url(it).present? }

  # Tells the team `run` waits (or, with reminder:, still waits). Each channel is tried on its
  # own; a failure is logged (notify.failed channel= status=) without body or URL. Answers the
  # channels that failed. Nothing is sent without Setting#public_url: the link would be wrong.
  def announce(run, reminder: false, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new)
    link = inbox_link(run)
    unless link
      log.info("notify.skipped", reason: "no_public_url", run_id: run.id)
      return []
    end

    hold = run.events.where(kind: "held").reorder(id: :desc).first&.data.to_h
    enabled_channels.reject do |channel|
      status = deliver(channel, link, http:, mailer:) { message(run, hold, reminder) }
      log_delivery(log, channel, status, run_id: run.id)
    end
  end

  # Tells the team `trigger` failed Trigger::FAILING_AT times in a row (or the block's text), on
  # the same channels as a hold, with a link to its edit page. Answers the channels that failed.
  def announce_trigger(trigger, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new, &text)
    base = Setting.current&.public_url
    if base.blank?
      log.info("notify.skipped", reason: "no_public_url", trigger_id: trigger.id)
      return []
    end

    link = "#{base.delete_suffix("/")}/triggers/#{trigger.id}/edit"
    text ||= proc { I18n.t("notifications.trigger_failed", name: trigger.name, failures: Trigger::FAILING_AT) }
    enabled_channels.reject do |channel|
      status = deliver(channel, link, http:, mailer:, &text)
      log_delivery(log, channel, status, trigger_id: trigger.id)
    end
  end

  # Tells the team `run` failed or was interrupted, when notify_failures is on and Run#announce_failure?
  # agrees, on the same channels as a hold, with a link to the run. Names the agent and the run,
  # never its error, input or output. Answers the channels that failed.
  def announce_run_failed(run, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new)
    return [] unless notify_failures? && run.announce_failure?

    base = Setting.current&.public_url
    if base.blank?
      log.info("notify.skipped", reason: "no_public_url", run_id: run.id)
      return []
    end

    link = "#{base.delete_suffix("/")}/runs/#{run.id}"
    enabled_channels.reject do |channel|
      status = deliver(channel, link, http:, mailer:) { I18n.t("notifications.run_failed.#{run.status}", name: run.package.name, run: run.label) }
      log_delivery(log, channel, status, run_id: run.id)
    end
  end

  # Tells the team the last Trigger::DELIVERY_FAILING_AT deliveries of `trigger`'s outputs failed,
  # on the same channels and with the same link as #announce_trigger. Answers the channels that
  # failed.
  def announce_delivery_failing(trigger, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new)
    announce_trigger(trigger, http:, mailer:, log:) { I18n.t("notifications.delivery_failed", name: trigger.name, failures: Trigger::DELIVERY_FAILING_AT) }
  end

  # Tells the team the OAuth sign-in of `connection`'s MCP server expired (McpConnection#expire!),
  # on the same channels as a hold, with a link to Connections → MCP servers. Answers the channels
  # that failed.
  def announce_mcp_expired(connection, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new)
    base = Setting.current&.public_url
    if base.blank?
      log.info("notify.skipped", reason: "no_public_url", mcp_connection_id: connection.id)
      return []
    end

    link = "#{base.delete_suffix("/")}/connections/mcp"
    name = connection.mcp_server.name
    enabled_channels.reject do |channel|
      status = deliver(channel, link, http:, mailer:) { I18n.t("notifications.mcp_expired", name:) }
      log_delivery(log, channel, status, mcp_connection_id: connection.id)
    end
  end

  # One test message per enabled channel (see test_by). The failed ones.
  def send_test(by:, http: Colmena::Webhook.new, mailer: Colmena::Mailer.default, log: Colmena::Log.new)
    enabled_channels.reject do |channel|
      status = case channel
      when "email" then mailer.deliver(to: by.email_address, subject: I18n.t("notifications.test.subject"), body: I18n.t("notifications.test.body"))
      else http.post(webhook_url(channel), payload(channel, I18n.t("notifications.test.body"), nil))
      end
      sent = log_delivery(log, channel, status)
      sent
    rescue => error
      log.error("notify.failed", channel:, error_class: error.class.name)
      false
    end
  end

  private

  def inbox_link(run)
    base = Setting.current&.public_url
    base.present? ? "#{base.delete_suffix("/")}/inbox/#{run.id}" : nil
  end

  # One channel's message: `text` (a block) in each recipient's language for email, in the
  # instance's for Slack and Teams. True, a webhook's HTTP status or an error class.
  def deliver(channel, link, http:, mailer:, &text)
    if channel == "email"
      recipients.each do |user|
        subject = I18n.with_locale(user.locale, &text)
        mailer.deliver(to: user.email_address, subject:, body: "#{subject}\n\n#{link}\n")
      end
      true
    else
      text = I18n.with_locale(Setting.current&.default_locale || I18n.default_locale, &text)
      http.post(webhook_url(channel), payload(channel, text, link))
    end
  rescue => error
    error.class.name
  end

  # Logs notify.sent (status=ok) or notify.failed with the status, never body or URL; answers
  # whether it was sent (true from email, a 2xx from a webhook).
  def log_delivery(log, channel, status, **fields)
    sent = status == true || (status.is_a?(Integer) && status.between?(200, 299))
    log.info(sent ? "notify.sent" : "notify.failed", channel:, status: sent ? "ok" : status.to_s, **fields)
    sent
  end

  # Active people who can decide (Policy :decide), each in their own language.
  def recipients = User.active.where(role: Policy::RULES.fetch(:decide))

  def message(run, hold, reminder)
    agent = run.package.name
    text = (hold["awaiting"] == "input") ? I18n.t("notifications.held.input", agent:) : I18n.t("notifications.held.approval", agent:, tool: hold["tool"].to_s.gsub(TOOL_UNSAFE, ""))
    reminder ? I18n.t("notifications.reminder", text:) : text
  end

  # Slack: {"text"}; Teams: an Adaptive Card with the text and a button to the Inbox.
  def payload(channel, text, link)
    return {"text" => [text, link].compact.join("\n")} if channel == "slack"

    card = {"$schema" => "http://adaptivecards.io/schemas/adaptive-card.json", "type" => "AdaptiveCard", "version" => "1.4",
            "body" => [{"type" => "TextBlock", "text" => text, "wrap" => true}]}
    card["actions"] = [{"type" => "Action.OpenUrl", "title" => I18n.t("notifications.open_inbox"), "url" => link}] if link
    {"type" => "message", "attachments" => [{"contentType" => "application/vnd.microsoft.card.adaptive", "content" => card}]}
  end

  def email_needs_smtp
    return unless email_enabled? && email_enabled_changed?

    errors.add(:email_enabled, :smtp_missing) unless (@mailer || Colmena::Mailer.default).configured?
  end

  def webhooks_are_public_https
    CHANNELS.each do |channel|
      attribute = :"#{channel}_webhook_url"
      url = self[attribute]
      next if url.blank? || !will_save_change_to_attribute?(attribute)
      next errors.add(attribute, :too_long, count: MAX_URL) if url.size > MAX_URL
      next errors.add(attribute, :hidden_characters) if url.match?(HIDDEN)
      next errors.add(attribute, :https_only) unless https?(url)

      problem = Colmena::PublicAddress.check(url, resolver: @resolver || Addrinfo)
      errors.add(attribute, problem, host: URI.parse(url).host) if problem
    end
  end

  def https?(url)
    uri = URI.parse(url)
    uri.is_a?(URI::HTTPS) && uri.host.present?
  rescue URI::InvalidURIError
    false
  end
end
