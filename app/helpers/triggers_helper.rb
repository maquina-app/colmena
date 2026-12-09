# frozen_string_literal: true

# Words for triggers: the cron in plain language, the list's "next or last" column, delivery
# statuses and the agents list's "Se activa" column.
module TriggersHelper
  DAYS = %w[sunday monday tuesday wednesday thursday friday saturday].freeze
  NUMBER = /\A\d{1,2}\z/
  # The headers each verifier reads, described under triggers.calling.headers.
  CALL_HEADERS = {"colmena" => %w[X-Colmena-Signature X-Colmena-Timestamp X-Colmena-Delivery], "github" => %w[X-Hub-Signature-256 X-GitHub-Delivery],
                  "stripe" => %w[Stripe-Signature], "linear" => %w[Linear-Signature Linear-Delivery], "bearer" => %w[Authorization Idempotency-Key]}.freeze

  # "Todos los días a las 09:00", "De lunes a viernes a las 09:00", "Los lunes a las 09:00",
  # "Lunes, miércoles y viernes a las 09:00", "Cada 15 minutos"; any other shape is "Horario
  # personalizado" (the cron is shown next to it).
  def cron_words(cron)
    minute, hour, monthday, month, weekday = cron.to_s.split(" ")
    return t("triggers.cron.custom") unless Trigger.valid_cron?(cron) && monthday == "*" && month == "*"

    if hour == "*" && weekday == "*"
      return t("triggers.cron.every_minute") if minute == "*"
      # "*/N" restarts at minute 0 of every hour: it is "every N minutes" only when N divides 60.
      every = minute[%r{\A\*/(\d{1,2})\z}, 1].to_i
      return t("triggers.cron.every_minute") if every == 1
      return t("triggers.cron.every_minutes", n: every) if every > 1 && (60 % every).zero?
    end
    return t("triggers.cron.custom") unless minute.match?(NUMBER) && hour.match?(NUMBER) && hour.to_i < 24

    at = format("%02d:%02d", hour.to_i, minute.to_i)
    case weekday
    when "*" then t("triggers.cron.daily", time: at)
    when "1-5" then t("triggers.cron.weekdays", time: at)
    when /\A[0-6]\z/ then t("triggers.cron.one_day", day: t("triggers.days.#{DAYS[weekday.to_i]}"), time: at)
    when /\A[0-6](,[0-6])+\z/
      *first, last = weekday.split(",").map { t("triggers.days.#{DAYS[it.to_i]}") }
      t("triggers.cron.some_days", days: t("triggers.cron.list", first: first.join(", "), last:), time: at)
    else t("triggers.cron.custom")
    end
  end

  # "Webhook, firma de Linear".
  def trigger_verifier_words(trigger) = t("triggers.when.webhook", signature: t("triggers.signatures.#{trigger.verifier}"))

  # "Token" for a bearer trigger, "Secreto de firma" for one that signs.
  def trigger_secret_label(trigger) = t(trigger.bearer? ? "triggers.form.token" : "triggers.form.secret")

  # The /hooks/<slug> path and the full URL to copy.
  def trigger_hook_path(trigger) = "/hooks/#{trigger.slug}"

  def trigger_hook_url(trigger) = secret_base_url.delete_suffix("/") + trigger_hook_path(trigger)

  # [[header, what to send]] for a webhook's "How to call it", as Trigger::Verifier reads them.
  def trigger_call_headers(trigger)
    CALL_HEADERS.fetch(trigger.verifier).map do |header|
      required = header == "Idempotency-Key" && trigger.require_idempotency_key
      [header, t(required ? "triggers.calling.idempotency_required" : "triggers.calling.headers.#{trigger.verifier}.#{header}")]
    end
  end

  # "vence 9 mar 18:22" (or "venció …") for a bearer token that expires, "no vence" for one made
  # before tokens expired; nil for a signing secret.
  def trigger_token_expiry(trigger)
    return t("triggers.token.never") if trigger.token_never_expires?

    at = trigger.secret_expires_at or return
    t(trigger.secret_expired? ? "triggers.token.expired" : "triggers.token.expires", time: format_time(at))
  end

  # A curl call for the senders a team writes itself (colmena, bearer); nil for a service's own.
  # The body is a sample of the active version's input (#sample_input), single-quoted for sh.
  def trigger_curl(trigger)
    url = trigger_hook_url(trigger)
    body = "'#{JSON.generate(trigger.package&.active_version&.sample_input || {}).gsub("'") { "'\\''" }}'"
    case trigger.verifier
    when "colmena"
      <<~SH.chomp
        body=#{body}
        ts=$(date +%s)
        sig=$(printf '%s.%s' "$ts" "$body" | openssl dgst -sha256 -hmac "$SECRET" | sed 's/^.* //')
        curl -X POST '#{url}' \\
          -H 'Content-Type: application/json' \\
          -H "X-Colmena-Timestamp: $ts" \\
          -H "X-Colmena-Signature: v1=$sig" \\
          -H "X-Colmena-Delivery: $(uuidgen)" \\
          -d "$body"
      SH
    when "bearer"
      <<~SH.chomp
        curl -X POST '#{url}' \\
          -H "Authorization: Bearer $TOKEN" \\
          -H 'Content-Type: application/json' \\
          -H "Idempotency-Key: $(uuidgen)" \\
          -d #{body}
      SH
    end
  end

  # [variant, label] for components/status.
  def trigger_status(trigger)
    variant, key = trigger.status
    [variant, t("triggers.status.#{key}", count: trigger.consecutive_failures)]
  end

  # "El último, 9 dic 18:22: respondió 502." for "Send outputs to" while its deliveries fail; nil
  # with no failed delivery on record.
  def trigger_delivery_failure(trigger)
    delivery = trigger.last_failed_delivery or return
    status = delivery.last_status.to_s[0, 40]
    reason = status.match?(/\A\d{3}\z/) ? t("triggers.form.delivery.answered", status:) : delivery_reason(status)
    t("triggers.form.delivery.last_failure", time: format_time(delivery.updated_at), reason:)
  end

  # /runs showing only this trigger's runs (failed ones, when it is failing).
  def trigger_runs_path(trigger, status: nil) = "/runs?#{Rack::Utils.build_query({trigger: trigger.name, status:}.compact)}"

  # [variant (nil: a muted word), label] for a delivery in the panel.
  def delivery_status(delivery) = [delivery.variant, t("triggers.deliveries.statuses.#{delivery.status}")]

  # The agents list's "Se activa" for a package: by kinds of its triggers.
  def package_starts(kinds)
    kinds = kinds.to_a.uniq.sort
    if kinds == %w[schedule webhook] then t("agents.starts.both")
    elsif kinds == %w[schedule] then t("agents.starts.schedule")
    elsif kinds == %w[webhook] then t("agents.starts.webhook")
    else t("agents.no_trigger")
    end
  end

  # The cron-preview frame's times: "lun 30 nov, 09:00" in the trigger's zone, plus the viewer's
  # zone in parentheses when it differs.
  def preview_time(time, zone)
    there = I18n.l(time.in_time_zone(zone), format: :preview)
    return there if Time.zone.tzinfo.name == ActiveSupport::TimeZone[zone]&.tzinfo&.name

    t("triggers.preview.both_zones", there:, here: I18n.l(time.in_time_zone, format: :preview))
  end
end
