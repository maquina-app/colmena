# frozen_string_literal: true

require "test_helper"

# "Send outputs to" on the trigger form: the URL (https, public, hint only), its delivery secret
# shown once, Replace secret and Remove. URLs use public IP literals so the address check resolves
# offline.
class TriggerDeliveryRouteTest < RouteTest
  URL = "https://93.184.216.34/colmena/receive?team=1"

  def daily = triggers(:daily_refunds)

  def form(**changes)
    {"name" => daily.name, "package_id" => daily.package_id.to_s, "cron" => daily.cron, "time_zone" => daily.time_zone, "input" => "",
     "overlap" => daily.overlap}.merge(changes.transform_keys(&:to_s))
  end

  test "saving a URL shows its delivery secret once and audits only the hint" do
    sign_in_as users(:maintainer)
    patch "/triggers/#{daily.id}", form(delivery_url: URL), SAME_ORIGIN
    assert last_response.redirect?

    trigger = daily.reload
    assert_equal [URL, "93.184.216.34/colmena/…"], [trigger.delivery_url, trigger.delivery_url_hint]
    secret = trigger.delivery_secret
    assert_equal "delivery", secret.scope
    assert_match(/\Acol_dlsec_[1-9A-HJ-NP-Za-km-z]{32}\z/, secret.value)
    refute_includes Trigger.connection.select_value("SELECT delivery_url FROM triggers WHERE id = #{trigger.id}"), "93.184.216.34", "encrypted at rest"
    event = AuditEvent.where(action: "trigger.updated").last
    assert_equal({"name" => "daily-refunds", "changed" => ["delivery_url"], "delivery_url_hint" => "93.184.216.34/colmena/…"}, event.data)
    refute_includes event.data.to_json, "team=1"

    follow_redirect!
    assert_includes last_response.body, secret.value
    assert_includes last_response.body, "Copia el secreto de envío ahora"
    get "/triggers/#{trigger.id}/edit"
    refute_includes last_response.body, secret.value
    assert_includes last_response.body, secret.masked
    assert_includes last_response.body, "93.184.216.34/colmena/…"
    refute_includes last_response.body, "team=1", "the URL itself is never shown again"
    assert_includes last_response.body, %(commandfor="replace-delivery-secret")
    assert_equal 1, last_response.body.scan(%(id="replace-delivery-secret")).size

    patch "/triggers/#{daily.id}", form(delivery_url: ""), SAME_ORIGIN
    assert_equal [URL, secret.id], [daily.reload.delivery_url, daily.delivery_secret_id], "a blank field keeps the stored URL and secret"
  end

  test "an http, private or hidden-character URL re-renders 422 with the error under the field" do
    users(:maintainer).update_column(:locale, "en")
    sign_in_as users(:maintainer)
    {"http://93.184.216.34/x" => "Use an https address.", "https://10.0.0.5/x" => "This address points inside your network",
     "https://93.184.216.34/x‮" => "Remove the invisible or control characters.",
     "https://93.184.216.34/#{"a" * 2048}" => "Use at most 2048 characters."}.each do |url, message|
      patch "/triggers/#{daily.id}", form(delivery_url: url), SAME_ORIGIN
      assert_equal 422, last_response.status, url
      assert_includes last_response.body, message
      assert_includes last_response.body, %(id="trigger-delivery-url-error")
    end
    assert_nil daily.reload.delivery_url
    assert_nil daily.delivery_secret
  end

  test "Replace secret makes a new one shown once; Remove clears the URL and its secret" do
    daily.update_from(form(delivery_url: URL), by: users(:owner))
    old = daily.delivery_secret.value
    sign_in_as users(:owner)
    get "/triggers/#{daily.id}/edit"
    assert_includes last_response.body, %(command="show-modal" commandfor="replace-delivery-secret"), "asks first"
    assert_includes last_response.body, "El receptor dejará de aceptar los envíos"

    post "/triggers/#{daily.id}/delivery_secret", {}, SAME_ORIGIN
    assert last_response.redirect?
    fresh = daily.reload.delivery_secret.value
    refute_equal old, fresh
    assert_equal "secret.replaced", AuditEvent.last.action
    follow_redirect!
    assert_includes last_response.body, fresh

    secret_id = daily.delivery_secret_id
    patch "/triggers/#{daily.id}", form(remove_delivery_url: "1"), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal [nil, nil, nil], [daily.reload.delivery_url, daily.delivery_url_hint, daily.delivery_secret_id]
    refute Secret.exists?(secret_id)
    assert_equal %w[secret.deleted trigger.updated], AuditEvent.order(:id).last(2).map(&:action)

    post "/triggers/#{daily.id}/delivery_secret", {}, SAME_ORIGIN
    assert_equal 404, last_response.status, "no URL, no secret to replace"
  end

  test "a new webhook trigger can send outputs too" do
    sign_in_as users(:maintainer)
    post "/triggers", {"kind" => "webhook", "name" => "gh-push", "package_id" => packages(:support_triage).id, "verifier" => "github",
                       "trusted_input" => "0", "delivery_url" => URL}, SAME_ORIGIN
    trigger = Trigger.find_by!(name: "gh-push")
    follow_redirect!
    assert_includes last_response.body, trigger.secret.value
    assert_includes last_response.body, trigger.delivery_secret.value
    refute_equal trigger.secret.value, trigger.delivery_secret.value
  end

  test "operators and viewers can't set a URL or replace its secret" do
    daily.update_from(form(delivery_url: URL), by: users(:owner))
    %i[operator viewer].each do |role|
      sign_in_as users(role)
      patch "/triggers/#{daily.id}", form(remove_delivery_url: "1"), SAME_ORIGIN
      assert_equal 403, last_response.status
      post "/triggers/#{daily.id}/delivery_secret", {}, SAME_ORIGIN
      assert_equal 403, last_response.status
    end
    assert_equal URL, daily.reload.delivery_url
  end

  test "the form section, the failing line and the run's Delivery fact render in es and en" do
    daily.update_from(form(delivery_url: URL), by: users(:owner))
    daily.update_column(:consecutive_delivery_failures, 3)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: daily)
    Run.claim(run.id)
    run.reload.finish!("done")
    run.output_delivery.update!(status: "failed", attempts: 3, last_status: "500")
    run.record_event!("output_delivery", {"attempt" => 3, "status" => "500"})
    run.record_event!("output_delivery", {"attempt" => 1, "status" => "private_address"})
    owner = users(:owner)
    {"es" => ["Enviar resultados a", "Los últimos 3 envíos fallaron", "el receptor respondió 500.", "Envío", "No pudo enviar el resultado y los archivos (intento 3)", "La dirección apunta a una red privada"],
     "en" => ["Send outputs to", "The last 3 outputs weren&#39;t delivered", "the receiver answered 500.", "Delivery", "Couldn&#39;t send the result and files (attempt 3)", "The address points inside a private network"]}.each do |locale, words|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/triggers/#{daily.id}/edit"
      assert_equal 200, last_response.status
      words.first(3).each { assert_includes last_response.body, it, locale }
      assert_includes last_response.body, %(type="url" inputmode="url" maxlength="2048")
      get "/runs/#{run.id}/outputs"
      assert_includes last_response.body, words[3]
      assert_includes last_response.body, %(data-variant="failed")
      get "/runs/#{run.id}"
      words.last(2).each { assert_includes last_response.body, it, locale }
    end
    get "/triggers"
    assert_includes last_response.body, "Outputs failing", "the list says so too"
    assert_includes last_response.body, %(href="/triggers/#{daily.id}/edit#trigger-delivery")
    get "/triggers/new"
    assert_includes last_response.body, "Send outputs to"
  end
end
