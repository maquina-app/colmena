# frozen_string_literal: true

require "test_helper"

class NotificationSettingsRouteTest < RouteTest
  test "owner sees the avisos tab in es and en" do
    owner = users(:owner)
    {"es" => ["Avisos", "Recordar si nadie decide en", "Configura COLMENA_SMTP_URL en el servidor", "Avisar también cuando una ejecución falla"],
     "en" => ["Notifications", "Remind again if nobody decides within", "Set COLMENA_SMTP_URL on the server", "Also tell the team when a run fails"]}.each do |locale, texts|
      owner.update_column(:locale, locale)
      sign_in_as owner
      get "/team/notifications"
      assert_equal 200, last_response.status
      texts.each { assert_includes last_response.body, it, locale }
    end
  end

  test "owner saves (redirect + audit)" do
    sign_in_as users(:owner)

    patch "/notification_settings", {"reminder_minutes" => "120", "slack_webhook_url" => ""}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal "/team/notifications", URI(last_response.location).path
    assert_equal 120, NotificationSetting.current.reminder_minutes
    assert_equal ["notifications.updated", {"changed" => ["reminder_minutes"]}], AuditEvent.last.values_at(:action, :data)
    follow_redirect!
    assert_includes last_response.body, "Guardado"
  end

  test "the owner turns failure notices on and off" do
    sign_in_as users(:owner)
    patch "/notification_settings", {"notify_failures" => "1", "reminder_minutes" => ""}, SAME_ORIGIN
    assert NotificationSetting.current.notify_failures?
    assert_equal ["notify_failures"], AuditEvent.last.data["changed"]
    patch "/notification_settings", {"notify_failures" => "0", "reminder_minutes" => ""}, SAME_ORIGIN
    refute NotificationSetting.current.notify_failures?
  end

  test "invalid is 422 with the error inline" do
    sign_in_as users(:owner)

    patch "/notification_settings", {"teams_webhook_url" => "http://teams.example.com/x"}, SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="notify-teams-error")
    assert_includes last_response.body, "Usa una dirección https."
    assert_includes last_response.body, "Pégala de nuevo: por seguridad, una dirección rechazada no se vuelve a mostrar."
    assert_includes last_response.body, %(autofocus aria-invalid="true" aria-describedby="notify-teams-hint notify-teams-error")
    assert_includes last_response.body, "La prueba usa lo que hay en el formulario, sin guardarlo."
  end

  test "a saved webhook shows only its hint" do
    NotificationSetting.create!(id: 1).update_columns(slack_webhook_url: "https://hooks.slack.com/services/T0/B0/SECRETPART", slack_webhook_hint: "hooks.slack.com/services/…")
    sign_in_as users(:owner)

    get "/team/notifications"

    assert_includes last_response.body, "hooks.slack.com/services/…"
    assert_includes last_response.body, "Reemplazar"
    refute_includes last_response.body, "SECRETPART"
  end

  test "maintainer gets 403" do
    sign_in_as users(:maintainer)

    get "/team/notifications"
    assert_equal 403, last_response.status
    patch "/notification_settings", {"reminder_minutes" => "30"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    patch "/notification_settings", {"test" => "1"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    assert_equal 0, NotificationSetting.count
  end

  test "the test send reports a failed channel" do
    Setting.current.update_column(:public_url, "https://colmena.example.com")
    # Stored directly: a loopback URL never passes the save check, and the send-time check
    # refuses it again, so nothing leaves the machine.
    NotificationSetting.create!(id: 1).update_columns(slack_webhook_url: "https://127.0.0.1/hook", teams_webhook_url: "https://localhost/hook")
    sign_in_as users(:owner)

    patch "/notification_settings", {"test" => "1"}, SAME_ORIGIN

    assert last_response.redirect?, "without Turbo, a redirect with a notice"
    follow_redirect!
    assert_includes last_response.body, "No se pudo enviar a: Slack, Teams"
  end

  test "the test send uses the form as typed, saves nothing and answers in place" do
    Setting.current.update_column(:public_url, "https://colmena.example.com")
    sign_in_as users(:owner)
    turbo = SAME_ORIGIN.merge("HTTP_ACCEPT" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml")

    patch "/notification_settings", {"test" => "1", "reminder_minutes" => "30"}, turbo
    assert_equal 200, last_response.status
    assert_equal "text/vnd.turbo-stream.html; charset=utf-8", last_response.headers["content-type"]
    assert_includes last_response.body, %(<turbo-stream action="update" target="notify-test-result"><template>)
    assert_includes last_response.body, "Activa al menos un canal"
    refute NotificationSetting.exists?, "a test saves nothing"
    refute AuditEvent.exists?(action: "notifications.updated")

    patch "/notification_settings", {"test" => "1", "slack_webhook_url" => "http://hooks.slack.com/x"}, turbo
    assert_equal 422, last_response.status, "a typed URL is checked before anything is sent to it"
    assert_includes last_response.body, %(id="notify-slack-error")
  end

  test "Guardar comes first so Enter saves; the test button submits the same form" do
    sign_in_as users(:owner)
    get "/team/notifications"
    body = last_response.body
    assert_operator body.index(%(data-variant="primary">Guardar</button>)), :<, body.index(%(name="test" value="1"))
    assert_includes body, %(<button type="submit" form="notification-settings" name="test" value="1")
    assert_includes body, %(id="notify-test-result" role="status")
  end
end
