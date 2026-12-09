# frozen_string_literal: true

require "test_helper"

class TriggerPagesTest < RouteTest
  test "render in es and en" do
    linear = triggers(:linear_issues)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "webhook", trigger: linear, trusted_input: false)
    linear.deliveries.create!(status: "accepted", delivery_id: "d-1", run:, received_at: Time.current)
    linear.deliveries.create!(status: "bad_signature", received_at: Time.current)
    pages = {
      "/triggers" => {"es" => "Webhook, firma de Linear", "en" => "Webhook, Linear signature"},
      "/triggers/new" => {"es" => "Crear disparador", "en" => "Create trigger"},
      "/triggers/#{triggers(:daily_refunds).id}/edit" => {"es" => "Saltar si sigue en curso", "en" => "Skip if still running"},
      "/triggers/#{linear.id}/edit" => {"es" => "Firma inválida", "en" => "Bad signature"},
      "/triggers/preview?cron=0+9+*+*+1&tz=America%2FMexico_City" => {"es" => "Los lunes a las 09:00", "en" => "Mondays at 09:00"},
      "/runs/#{run.id}" => {"es" => "entrada no confiable", "en" => "untrusted input"},
      "/agents" => {"es" => "Horario y webhook", "en" => "Schedule and webhook"}
    }
    owner = users(:owner)
    %w[es en].each do |locale|
      owner.update_column(:locale, locale)
      sign_in_as owner
      pages.each do |path, words|
        get path
        assert_equal 200, last_response.status, "#{path} #{locale}"
        assert_includes last_response.body, words.fetch(locale), "#{path} #{locale}"
      end
    end
  end

  test "the list shows the human schedule, the hook path and status" do
    triggers(:monday_digest).update_column(:consecutive_failures, 4)
    triggers(:daily_refunds).pause!(by: users(:owner))
    sign_in_as users(:viewer)
    get "/triggers"
    body = last_response.body
    assert_includes body, "Every day at 09:00"
    assert_includes body, "/hooks/lin-7f3a9c01d2"
    refute_includes body, "trusted input"
    triggers(:linear_issues).update_column(:trusted_input, true)
    get "/triggers"
    body = last_response.body
    assert_includes body, "Webhook, Linear signature · trusted input", "an escalation is loud"
    assert_includes body, "4 failures in a row", "the real count"
    assert_includes body, %(href="/runs?trigger=monday-digest&amp;status=failed"), "a failing status leads to its failed runs"
    assert_includes body, "Paused"
    assert_includes body, "Times are Europe/Madrid"
    assert_includes body, %(href="/triggers")
  end

  test "a schedule's page lists its recent runs and links to all of them on Runs, filtered" do
    daily = triggers(:daily_refunds)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: daily)
    other = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    sign_in_as users(:maintainer)
    get "/triggers/#{daily.id}/edit"
    assert_includes last_response.body, "Ejecuciones recientes"
    assert_includes last_response.body, run.label
    assert_includes last_response.body, %(href="/runs?trigger=daily-refunds">Ver todas sus ejecuciones)

    users(:maintainer).update_column(:runs_seen_at, 1.hour.ago)
    seen = users(:maintainer).reload.runs_seen_at
    get "/runs?trigger=daily-refunds"
    assert_equal seen, users(:maintainer).reload.runs_seen_at, "one trigger's runs mark only the failures they show, never the whole count"
    assert_includes last_response.body, "Solo del disparador daily-refunds"
    assert_includes last_response.body, %(<a href="/runs">Ver todas</a>)
    assert_includes last_response.body, %(<input type="hidden" name="trigger" value="daily-refunds">)
    assert_includes last_response.body, %(href="/runs/#{run.id}")
    refute_includes last_response.body, %(href="/runs/#{other.id}")

    get "/runs?trigger=%3Cb%3E"
    refute_includes last_response.body, "Solo del disparador", "not a trigger name: ignored"
  end

  test "Run now says replay on a webhook and waits for a delivery; a zone unlike yours is named" do
    sign_in_as users(:operator)
    get "/triggers"
    body = last_response.body
    refute_includes body, "/triggers/#{triggers(:linear_issues).id}/runs", "nothing to replay yet"
    assert_includes body, "/triggers/#{triggers(:daily_refunds).id}/runs"

    run = Run.start!(version: package_versions(:triage_140), payload: {"issue" => "LIN-1"}, started_by: nil, source: "webhook", trigger: triggers(:linear_issues))
    triggers(:linear_issues).deliveries.create!(delivery_id: "d-1", status: "accepted", run:, received_at: Time.current)
    assert_equal Set[triggers(:linear_issues).id], Delivery.replayable_trigger_ids(Trigger.all)
    run.update_column(:content_purged_at, Time.current)
    assert_empty Delivery.replayable_trigger_ids(Trigger.all), "a purged input can't be replayed"
    run.update_column(:content_purged_at, nil)
    triggers(:daily_refunds).update_column(:time_zone, "Asia/Tokyo")
    get "/triggers"
    body = last_response.body
    assert_includes body, "/triggers/#{triggers(:linear_issues).id}/runs"
    assert_includes body, "Repetir la última entrega"
    assert_includes body, "Todos los días a las 09:00 (Asia/Tokyo)"
  end

  test "an empty list" do
    Trigger.delete_all
    sign_in_as users(:viewer)
    get "/triggers"
    assert_includes last_response.body, "No triggers yet"
  end

  test "cron words" do
    helper = Object.new.extend(ApplicationHelper, TriggersHelper)
    I18n.with_locale(:es) do
      {"*/15 * * * *" => "Cada 15 minutos", "0 9 * * *" => "Todos los días a las 09:00", "30 8 * * 1-5" => "De lunes a viernes a las 08:30",
       "0 18 * * 5" => "Los viernes a las 18:00", "0 9 * * 1,3,5" => "Los lunes, miércoles y viernes a las 09:00",
       "0 9 1 * *" => "Horario personalizado", "nope" => "Horario personalizado",
       "*/45 * * * *" => "Horario personalizado", "*/1 * * * *" => I18n.t("triggers.cron.every_minute"), "0 24 * * *" => "Horario personalizado"}.each do |cron, words|
        assert_equal words, helper.cron_words(cron), cron
      end
    end
  end

  test "runs started by triggers say so" do
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: triggers(:daily_refunds))
    manual = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner), trigger: triggers(:daily_refunds))
    sign_in_as users(:owner)
    get "/runs"
    assert_includes last_response.body, "Horario daily-refunds"
    assert_includes last_response.body, "A mano, Ana Owner, desde el disparador daily-refunds"
    assert_includes last_response.body, %(value="webhook")
    get "/runs/#{manual.id}"
    assert_includes last_response.body, "desde el disparador daily-refunds"
    get "/runs/#{run.id}"
    assert_includes last_response.body, "iniciada por el horario daily-refunds"
  end

  test "the agent select offers only agents with an active version" do
    idle = Package.create!(name: "aaa-idle")
    sign_in_as users(:owner)

    get "/triggers/new"
    body = last_response.body
    assert_includes body, %(<option value="#{idle.id}" disabled>aaa-idle (sin versión activa)</option>)
    assert_includes body, %(<option value="#{packages(:support_triage).id}" selected>support-triage</option>)
    refute_includes body, "trigger-package-hint"

    users(:owner).update_column(:locale, "en")
    get "/triggers/new"
    assert_includes last_response.body, "aaa-idle (no active version)"
  end

  test "with no runnable agent the select says why, and a trigger keeps its own agent" do
    packages(:support_triage).update_column(:active_version_id, nil)
    sign_in_as users(:owner)

    get "/triggers/new"
    assert_includes last_response.body, %(aria-describedby="trigger-package-hint")
    assert_includes last_response.body, "Ningún agente tiene una versión activa todavía"
    refute_match(/<option [^>]*selected/, last_response.body[/<select[^>]*id="trigger-package".*?<\/select>/m])

    get "/triggers/#{triggers(:daily_refunds).id}/edit"
    assert_includes last_response.body, %(<option value="#{packages(:support_triage).id}" selected>support-triage (sin versión activa)</option>)
  end

  test "a new webhook defaults to the Colmena signature" do
    sign_in_as users(:owner)
    get "/triggers/new"
    assert_includes last_response.body, %(<option value="colmena" selected>Firma de Colmena (HMAC)</option>)
    refute_match(/<option value="linear" selected/, last_response.body)
    assert_match(/<div data-trigger-form-target="pasted" hidden>/, last_response.body)
  end

  test "a bearer trigger calls its secret a token" do
    bearer = Trigger.create_from({"kind" => "webhook", "name" => "ci-push", "package_id" => packages(:support_triage).id, "verifier" => "bearer"}, by: users(:owner))
    owner = users(:owner)
    sign_in_as owner

    get "/triggers/#{bearer.id}/edit"
    assert_includes last_response.body, %(<span data-team-part="field-label" id="trigger-secret-label">Token bearer</span>)
    get "/triggers/#{triggers(:linear_issues).id}/edit"
    assert_includes last_response.body, %(id="trigger-secret-label">Secreto de firma</span>)

    owner.update_column(:locale, "en")
    post "/triggers/#{bearer.id}/secret", {}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "Bearer token replaced."
    assert_includes last_response.body, %(aria-label="Bearer token")
    assert_includes last_response.body, %(id="trigger-secret-label">Bearer token</span>)
  end

  test "a webhook's page says how to call it" do
    colmena = Trigger.create_from({"kind" => "webhook", "name" => "deploys", "package_id" => packages(:support_triage).id, "verifier" => "colmena"}, by: users(:owner))
    owner = users(:owner)
    sign_in_as owner

    get "/triggers/#{colmena.id}/edit"
    body = last_response.body
    assert_includes body, "Cómo llamarlo"
    %w[X-Colmena-Signature X-Colmena-Timestamp X-Colmena-Delivery ?wait=N].each { assert_includes body, %(<dt data-mono="true">#{it}</dt>) }
    assert_includes body, "<dt>Respuestas</dt>", "a word, not code"
    assert_includes body, "<li>413: pasa de 1 MB</li>"
    assert_includes body, "v1= y el HMAC-SHA256 en hexadecimal de «&lt;timestamp&gt;.&lt;cuerpo&gt;»"
    assert_includes body, "curl -X POST &#39;http://example.org/hooks/#{colmena.slug}&#39;"
    assert_includes body, "openssl dgst -sha256 -hmac"
    assert_includes body, "body=&#39;{}&#39;", "no input schema: an empty object"

    active = packages(:support_triage).active_version
    active.update_column(:manifest, active.manifest.merge("inputs" => {"schema" => "schemas/input.json"}))
    FileUtils.mkdir_p(active.runtime_path.join("app/schemas"))
    File.write(active.runtime_path.join("app/schemas/input.json"), JSON.generate({"type" => "object", "required" => ["issue_id"], "properties" => {"issue_id" => {"type" => "string"}}}))
    get "/triggers/#{colmena.id}/edit"
    assert_includes last_response.body, "body=&#39;{&quot;issue_id&quot;:&quot;…&quot;}&#39;"

    get "/triggers/#{triggers(:linear_issues).id}/edit"
    assert_includes last_response.body, %(<dt data-mono="true">Linear-Signature</dt>)
    refute_includes last_response.body, "curl"

    owner.update_column(:locale, "en")
    get "/triggers/#{colmena.id}/edit"
    assert_includes last_response.body, "How to call it"
    assert_includes last_response.body, "Unix time in seconds. Refused when more than 5 minutes off."
  end

  test "the call headers cover every verifier in both locales" do
    helper = Object.new.extend(ApplicationHelper, TriggersHelper)
    assert_equal Trigger::VERIFIERS.sort, TriggersHelper::CALL_HEADERS.keys.sort
    %i[es en].each do |locale|
      I18n.with_locale(locale) do
        Trigger::VERIFIERS.each do |verifier|
          trigger = Trigger.new(verifier:)
          helper.trigger_call_headers(trigger).each { |header, text| refute_includes text, "Translation missing", "#{locale} #{verifier} #{header}" }
          assert I18n.exists?("triggers.calling.lede.#{verifier}"), "#{locale} #{verifier}"
        end
      end
    end
  end

  test "the nav lists triggers after agents" do
    sign_in_as users(:viewer)
    get "/triggers"
    nav = last_response.body
    assert_operator nav.index(%(href="/agents")), :<, nav.index(%(href="/triggers"))
  end
end
