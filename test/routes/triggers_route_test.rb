# frozen_string_literal: true

require "test_helper"

class TriggersRouteTest < RouteTest
  def daily = triggers(:daily_refunds)

  def linear = triggers(:linear_issues)

  def schedule_params(**changes)
    {"kind" => "schedule", "name" => "weekday-digest", "package_id" => packages(:support_triage).id.to_s, "cron" => "0 9 * * 1-5",
     "time_zone" => "America/Mexico_City", "input" => "", "overlap" => "skip"}.merge(changes.transform_keys(&:to_s))
  end

  test "operator cannot create" do
    sign_in_as users(:operator)
    assert_no_difference -> { Trigger.count } do
      post "/triggers", schedule_params, SAME_ORIGIN
    end
    assert_equal 403, last_response.status
    %W[/triggers/new /triggers/#{daily.id}/edit /triggers/preview?cron=*+*+*+*+*].each do |path|
      get path
      assert_equal 403, last_response.status, path
    end
    [[:patch, "/triggers/#{daily.id}"], [:delete, "/triggers/#{daily.id}"], [:put, "/triggers/#{daily.id}/pause"],
      [:delete, "/triggers/#{daily.id}/pause"], [:post, "/triggers/#{linear.id}/secret"]].each do |verb, path|
      send(verb, path, {}, SAME_ORIGIN)
      assert_equal 403, last_response.status, "#{verb} #{path}"
    end
    get "/triggers"
    assert_equal 200, last_response.status
    refute_includes last_response.body, "/triggers/new"
    refute_includes last_response.body, "/triggers/#{daily.id}/edit"
  end

  test "maintainer creates a schedule" do
    sign_in_as users(:maintainer)
    post "/triggers", schedule_params(input: %({"repos": ["api"]})), SAME_ORIGIN

    trigger = Trigger.find_by!(name: "weekday-digest")
    assert last_response.redirect?
    assert_equal "/triggers/#{trigger.id}/edit", URI(last_response.location).path
    assert_equal [{"repos" => ["api"]}, "schedule", true], [trigger.input, trigger.kind, trigger.trusted_input]
    assert trigger.next_fire_at
  end

  test "editing says the kind is fixed, a paused schedule's preview says it won't run, and the input shows an example" do
    triggers(:daily_refunds).pause!(by: users(:owner))
    sign_in_as users(:maintainer)
    get "/triggers/#{triggers(:daily_refunds).id}/edit"
    body = last_response.body
    refute_includes body, "trigger-form#choose", "no switch that looks live"
    assert_includes body, "no se puede cambiar"
    assert_includes body, "&amp;paused=1"
    get "/triggers/preview?cron=0+9+*+*+*&tz=America/Mexico_City&paused=1"
    assert_includes last_response.body, "En pausa: no se ejecuta hasta que lo reanudes."
    refute_includes last_response.body, "Siguientes"
  end

  test "a bad name or cron re-renders with 422" do
    users(:maintainer).update_column(:locale, "en")
    sign_in_as users(:maintainer)
    post "/triggers", schedule_params(name: "Bad Name", cron: "@daily"), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Isn&#39;t valid."
    assert_includes last_response.body, "That isn&#39;t a valid schedule. It takes five fields: minute (0–59), hour (0–23), day (1–31), month (1–12) and day of the week (0–6, 0 is Sunday)."
    assert_includes last_response.body, %(id="trigger-name" name="name" value="Bad Name" autofocus), "the first error takes the focus"
    assert_equal 1, last_response.body.scan("autofocus").size
    assert_includes last_response.body, %(src="/triggers/preview?cron=&amp;tz=), "the preview doesn't repeat the error"

    post "/triggers", schedule_params(input: "[1]"), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "The input must be a JSON object, in braces."
  end

  test "a failed schedule keeps the webhook trust choice on untrusted" do
    sign_in_as users(:maintainer)
    post "/triggers", schedule_params(cron: "@daily"), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_match(/name="trusted_input" value="0" checked/, last_response.body)
    refute_match(/name="trusted_input" value="1" checked/, last_response.body)
  end

  test "a stripe webhook without a pasted secret is 422" do
    sign_in_as users(:owner)
    post "/triggers", {"kind" => "webhook", "name" => "payments", "package_id" => packages(:support_triage).id, "verifier" => "stripe", "secret" => ""}, SAME_ORIGIN
    assert_equal 422, last_response.status
    refute Trigger.exists?(name: "payments")
  end

  test "create webhook shows secret once" do
    sign_in_as users(:maintainer)
    post "/triggers", {"kind" => "webhook", "name" => "gh-push", "package_id" => packages(:support_triage).id, "verifier" => "github", "trusted_input" => "0"}, SAME_ORIGIN
    trigger = Trigger.find_by!(name: "gh-push")
    plaintext = trigger.secret.value
    assert_match(/\Acol_whsec_/, plaintext)

    follow_redirect!
    assert_includes last_response.body, plaintext
    assert_includes last_response.body, "/hooks/#{trigger.slug}"
    assert_includes last_response.body, "Cópialo ahora"

    get "/triggers/#{trigger.id}/edit"
    refute_includes last_response.body, plaintext
    assert_includes last_response.body, trigger.secret.masked
  end

  test "only the owner turns a webhook's trusted input on; a maintainer can keep it or turn it off" do
    sign_in_as users(:maintainer)
    get "/triggers/#{linear.id}/edit"
    assert_includes last_response.body, %(<input type="radio" name="trusted_input" value="1" disabled>)
    assert_includes last_response.body, "Solo quien tiene el rol Administración puede elegir Confiable."

    params = {"name" => linear.name, "package_id" => linear.package_id, "trusted_input" => "1", "_method" => "patch"}
    post "/triggers/#{linear.id}", params, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Solo quien tiene el rol Administración puede marcar como confiable lo que llega."
    refute linear.reload.trusted_input

    post "/triggers", {"kind" => "webhook", "name" => "gh-trusted", "package_id" => packages(:support_triage).id, "verifier" => "github", "trusted_input" => "1"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    refute Trigger.exists?(name: "gh-trusted")

    linear.update_columns(trusted_input: true)
    get "/triggers/#{linear.id}/edit"
    refute_includes last_response.body, %(value="1" disabled), "a trusted trigger's maintainer may keep it trusted"
    post "/triggers/#{linear.id}", params.merge("name" => "linear-kept"), SAME_ORIGIN
    assert linear.reload.trusted_input
    other = Package.create!(name: "payments-agent", active_version: package_versions(:triage_150))
    post "/triggers/#{linear.id}", params.merge("name" => "linear-kept", "package_id" => other.id), SAME_ORIGIN
    assert_equal 422, last_response.status, "a trusted webhook moved to another agent needs the owner too"
    assert_equal packages(:support_triage).id, linear.reload.package_id

    post "/triggers/#{linear.id}", params.merge("trusted_input" => "0"), SAME_ORIGIN
    refute linear.reload.trusted_input
  end

  test "the owner turns a webhook's trusted input on" do
    sign_in_as users(:owner)
    post "/triggers/#{linear.id}", {"name" => linear.name, "package_id" => linear.package_id, "trusted_input" => "1", "_method" => "patch"}, SAME_ORIGIN

    assert linear.reload.trusted_input
    assert_equal ["trusted_input"], AuditEvent.where(action: "trigger.updated").last.data["changed"]
  end

  test "replacing a secret records secret replaced and shows a generated one once" do
    trigger = Trigger.create_from({"kind" => "webhook", "name" => "colmena-push", "package_id" => packages(:support_triage).id, "verifier" => "colmena"}, by: users(:owner))
    old = trigger.secret.value
    sign_in_as users(:owner)

    post "/triggers/#{trigger.id}/secret", {}, SAME_ORIGIN
    assert last_response.redirect?
    fresh = trigger.secret.reload.value
    refute_equal old, fresh
    assert_equal "secret.replaced", AuditEvent.last.action
    follow_redirect!
    assert_includes last_response.body, fresh

    post "/triggers/#{linear.id}/secret", {"secret" => "lin_wh_new_pasted_value_9999"}, SAME_ORIGIN
    assert_equal "lin_wh_new_pasted_value_9999", linear.secret.reload.value
    follow_redirect!
    refute_includes last_response.body, "lin_wh_new_pasted_value_9999"
    post "/triggers/#{linear.id}/secret", {"secret" => " "}, SAME_ORIGIN
    assert_equal 422, last_response.status
  end

  test "update records changed fields" do
    sign_in_as users(:maintainer)
    patch "/triggers/#{daily.id}", schedule_params(name: "daily-refunds", cron: "0 10 * * *"), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal "0 10 * * *", daily.reload.cron
    assert_equal ["trigger.updated", ["cron"]], [AuditEvent.last.action, AuditEvent.last.data["changed"]]
  end

  test "pause and resume write audit events" do
    sign_in_as users(:maintainer)
    put "/triggers/#{daily.id}/pause", {}, SAME_ORIGIN
    assert last_response.redirect?
    assert daily.reload.paused?
    assert_equal "trigger.paused", AuditEvent.last.action

    delete "/triggers/#{daily.id}/pause", {}, SAME_ORIGIN
    refute daily.reload.paused?
    assert_equal "trigger.resumed", AuditEvent.last.action
  end

  test "delete removes the trigger" do
    id = linear.id
    sign_in_as users(:owner)
    delete "/triggers/#{id}", {}, SAME_ORIGIN
    assert last_response.redirect?
    refute Trigger.exists?(id)
    assert_equal "trigger.deleted", AuditEvent.last.action
  end

  test "run now on a schedule sends its input" do
    daily.update!(input_text: %({"days": 1}))
    sign_in_as users(:operator)
    post "/triggers/#{daily.id}/runs", {}, SAME_ORIGIN
    run = Run.last
    assert_equal "/runs/#{run.id}", URI(last_response.location).path
    assert_equal [{"days" => 1}, "manual", daily.id, users(:operator).id, true], [run.payload, run.source, run.trigger_id, run.started_by_id, run.trusted_input]
  end

  test "run now on a webhook replays the last accepted payload or says there is none" do
    sign_in_as users(:operator)
    assert_no_difference -> { Run.count } do
      post "/triggers/#{linear.id}/runs", {}, SAME_ORIGIN
    end
    assert last_response.redirect?
    follow_redirect!
    assert_includes last_response.body, "Aún no llega ninguna entrega que repetir"

    original = Run.start!(version: package_versions(:triage_140), payload: {"issue" => "LIN-1"}, started_by: nil, source: "webhook", trigger: linear, trusted_input: false)
    linear.deliveries.create!(status: "accepted", delivery_id: "d-9", run: original, received_at: Time.current)
    post "/triggers/#{linear.id}/runs", {}, SAME_ORIGIN
    run = Run.last
    assert_equal [{"issue" => "LIN-1"}, false, "manual"], [run.payload, run.trusted_input, run.source]

    original.update_columns(payload: nil, content_purged_at: Time.current)
    assert_no_difference -> { Run.count } do
      post "/triggers/#{linear.id}/runs", {}, SAME_ORIGIN
    end
  end

  test "a missing or unknown agent re-renders with 422" do
    sign_in_as users(:maintainer)
    assert_no_difference -> { Trigger.count } do
      post "/triggers", {"kind" => "webhook", "name" => "no-agent", "verifier" => "github"}, SAME_ORIGIN
    end
    assert_equal 422, last_response.status

    patch "/triggers/#{linear.id}", {"name" => "linear-issues", "package_id" => "999999999"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_equal packages(:support_triage).id, linear.reload.package_id
  end

  test "run now on a webhook uses the trigger's trust as it is now, not the delivery's" do
    sign_in_as users(:operator)
    trusted = Run.start!(version: package_versions(:triage_140), payload: {"issue" => "LIN-2"}, started_by: nil, source: "webhook", trigger: linear, trusted_input: true)
    linear.deliveries.create!(status: "accepted", delivery_id: "d-10", run: trusted, received_at: Time.current)

    post "/triggers/#{linear.id}/runs", {}, SAME_ORIGIN
    assert_equal [{"issue" => "LIN-2"}, false], [Run.last.payload, Run.last.trusted_input], "the trigger is untrusted now"

    linear.update_columns(trusted_input: true)
    post "/triggers/#{linear.id}/runs", {}, SAME_ORIGIN
    assert_equal true, Run.last.trusted_input
  end

  test "viewer cannot run now" do
    sign_in_as users(:viewer)
    post "/triggers/#{daily.id}/runs", {}, SAME_ORIGIN
    assert_equal 403, last_response.status
    get "/triggers"
    refute_includes last_response.body, "/triggers/#{daily.id}/runs"
  end

  test "preview frame shows the next times and stays 200 for a bad cron" do
    users(:owner).update_columns(locale: "en", time_zone: "Europe/Madrid")
    sign_in_as users(:owner)
    travel_to Time.utc(2026, 11, 29, 16) do
      get "/triggers/preview", {"cron" => "0 9 * * 1-5", "tz" => "America/Mexico_City"}
      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<turbo-frame id="cron-preview">)
      assert_includes last_response.body, "Weekdays at 09:00."
      assert_includes last_response.body, "Mon, Nov 30, 09:00 (Mon, Nov 30, 16:00 your time)"
    end

    get "/triggers/preview", {"cron" => "@daily", "tz" => "America/Mexico_City"}
    assert_equal 200, last_response.status
    assert_includes last_response.body, "It takes five fields"

    get "/triggers/preview", {"cron" => "", "tz" => "America/Mexico_City"}
    refute_includes last_response.body, "It takes five fields", "a fresh form shows no error"
  end

  test "a bearer trigger requires an Idempotency-Key unless the form turns it off" do
    owner = users(:owner)
    sign_in_as owner
    get "/triggers/new"
    assert_includes last_response.body, %(<div data-component="field" data-trigger-form-target="bearer" hidden>)
    assert_includes last_response.body, %(name="require_idempotency_key" value="1" checked disabled)

    bearer_params = {"kind" => "webhook", "name" => "ci-push", "package_id" => packages(:support_triage).id, "verifier" => "bearer", "trusted_input" => "0"}
    post "/triggers", bearer_params, SAME_ORIGIN
    assert Trigger.find_by!(name: "ci-push").require_idempotency_key, "on by default"
    post "/triggers", bearer_params.merge("name" => "ci-loose", "require_idempotency_key" => "0"), SAME_ORIGIN
    loose = Trigger.find_by!(name: "ci-loose")
    refute loose.require_idempotency_key
    post "/triggers", bearer_params.merge("name" => "gh-push", "verifier" => "github", "require_idempotency_key" => "1"), SAME_ORIGIN
    refute Trigger.find_by!(name: "gh-push").require_idempotency_key, "only bearer triggers carry it"

    get "/triggers/#{loose.id}/edit"
    assert_includes last_response.body, %(<input type="checkbox" id="trigger-idempotency" name="require_idempotency_key" value="1" aria-describedby="trigger-idempotency-hint">)
    assert_includes last_response.body, "Opcional: un ID único por entrega."
    post "/triggers/#{loose.id}", {"name" => "ci-loose", "package_id" => loose.package_id, "trusted_input" => "0",
                                    "require_idempotency_key" => "1", "_method" => "patch"}, SAME_ORIGIN
    assert loose.reload.require_idempotency_key
    assert_includes AuditEvent.where(action: "trigger.updated").last.data["changed"], "require_idempotency_key"
    get "/triggers/#{loose.id}/edit"
    assert_includes last_response.body, "Obligatorio: un ID único por entrega"
    assert_includes last_response.body, "-H &quot;Idempotency-Key: $(uuidgen)&quot;"

    get "/triggers/#{linear.id}/edit"
    refute_includes last_response.body, "require_idempotency_key", "a signed trigger has no such setting"
  end

  test "a bearer token's expiry shows on the list and the page, and a new token resets it" do
    owner = users(:owner)
    sign_in_as owner
    bearer = Trigger.create_from({"kind" => "webhook", "name" => "ci-push", "package_id" => packages(:support_triage).id, "verifier" => "bearer"}, by: owner)
    expires = I18n.with_locale(:es) { I18n.l(bearer.secret_expires_at.in_time_zone(owner.time_zone), format: :short) }

    get "/triggers"
    assert_includes last_response.body, "vence #{expires}"
    get "/triggers/#{bearer.id}/edit"
    assert_includes last_response.body, %(<span data-runs-part="muted">vence #{expires}</span>)

    bearer.update_column(:secret_expires_at, 1.day.ago)
    get "/triggers"
    assert_includes last_response.body, "Token vencido"
    assert_includes last_response.body, "venció "

    post "/triggers/#{bearer.id}/secret", {}, SAME_ORIGIN
    assert_in_delta 90.days.from_now, bearer.reload.secret_expires_at, 5
    refute bearer.secret_expired?
    assert_nil triggers(:linear_issues).secret_expires_at, "a signing secret doesn't expire"
  end

  test "a bearer token from before expiry says it never expires until a new one is generated" do
    owner = users(:owner)
    sign_in_as owner
    bearer = Trigger.create_from({"kind" => "webhook", "name" => "ci-old", "package_id" => packages(:support_triage).id, "verifier" => "bearer"}, by: owner)
    bearer.update_column(:secret_expires_at, nil)
    note = {es: "Este token no vence: genera uno nuevo para que venza en 90 días.", en: "This token never expires: generate a new one so it expires in 90 days."}

    get "/triggers"
    assert_includes last_response.body, "token bearer · no vence"
    get "/triggers/#{bearer.id}/edit"
    assert_includes last_response.body, %(<span data-runs-part="muted">#{note[:es]}</span>)
    get "/triggers/#{triggers(:linear_issues).id}/edit"
    refute_includes last_response.body, note[:es], "a signing secret has no expiry to nudge"

    owner.update_column(:locale, "en")
    get "/triggers"
    assert_includes last_response.body, "bearer token · never expires"
    refute_includes last_response.body, "Linear signature · never expires"
    get "/triggers/#{bearer.id}/edit"
    assert_includes last_response.body, note[:en]

    post "/triggers/#{bearer.id}/secret", {}, SAME_ORIGIN
    get "/triggers/#{bearer.id}/edit"
    refute_includes last_response.body, note[:en]
    get "/triggers"
    refute_includes last_response.body, "never expires"
  end
end
