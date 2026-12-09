# frozen_string_literal: true

require "test_helper"

class TeamRouteTest < RouteTest
  test "operator cannot invite" do
    sign_in_as users(:operator)

    assert_no_difference -> { Invitation.count } do
      post "/invitations", {"email_address" => "new@example.com", "role" => "viewer"}, SAME_ORIGIN
    end
    assert_equal 403, last_response.status
  end

  test "an operator gets 403 on people and 200 on the audit log" do
    sign_in_as users(:operator)

    get "/team"
    assert_equal 403, last_response.status

    AuditEvent.record!(actor: users(:owner), action: "api_token.revoked", subject: users(:owner))
    get "/team/audit"
    assert_equal 200, last_response.status
    refute_includes last_response.body, %(href="/team/tokens")
    assert_includes last_response.body, %(data-state="note">)
    refute_includes last_response.body, "Falló:", "a revocation is no failure"
    refute_includes last_response.body, "Registro:"
  end

  test "the owner invites someone and sees the link once" do
    sign_in_as users(:owner)
    post "/invitations", {"email_address" => "nora@example.com", "role" => "viewer"}, SAME_ORIGIN

    assert_equal "/team", URI(last_response.location).path
    follow_redirect!
    link = last_response.body[%r{http://example\.org/invitations/col_inv_\w+}]
    assert Invitation.find_usable(link.split("/").last)
    assert_includes last_response.body, "Invitación creada para nora@example.com."
    assert_includes last_response.body, "Copia este enlace y mándaselo a nora@example.com: Colmena no envía correos."
    assert_includes last_response.body, %(<meta name="turbo-cache-control" content="no-cache">)

    get "/team"
    refute_includes last_response.body, link
    post "/invitations", {"email_address" => "nora@example.com", "role" => "viewer"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Ya hay una invitación pendiente para ese correo: revócala en la lista para crear otra."
    assert_includes last_response.body, %(id="invite-dialog" aria-labelledby="invite-dialog-title" aria-describedby="invite-dialog-body" open data-dialog-open="modal")
    assert_includes last_response.body, %(<a href="/team" aria-current="page">Equipo</a>), "Equipo stays marked on POST /invitations"

    post "/api_tokens", {"name" => ""}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="token-dialog" aria-labelledby="token-dialog-title" aria-describedby="token-dialog-body" open data-dialog-open="modal")
  end

  test "a role is saved with Guardar, not on change, and removal says what it can't undo" do
    users(:owner).update_column(:created_at, 1.day.from_now)
    sign_in_as users(:owner)
    get "/team"
    assert_operator last_response.body.index("Ana Owner"), :<, last_response.body.index("Mario Maintainer"), "the owner comes first"
    operator = users(:operator)
    assert_includes last_response.body, %(data-controller="role-change" data-role-change-saved-value="operator" data-action="turbo:morph@document->role-change#sync")
    assert_includes last_response.body, %(aria-label="Guardar el rol de Olga Operator">Guardar</button>)
    refute_includes last_response.body, "auto-submit"
    assert_includes last_response.body, "se revocan sus tokens de API"
    assert_includes last_response.body, "No se puede deshacer"
    assert_includes last_response.body, %(action="/users/#{operator.id}")
  end

  test "instance settings name the public URL's form, and say why the key backup matters" do
    sign_in_as users(:owner)
    patch "/settings", {"team_name" => "Equipo Maquina", "default_locale" => "es", "public_url" => "colmena"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "Escribe la dirección completa, como https://colmena.example.com."
    assert_match(/id="setting-public-url"[^>]* autofocus aria-invalid="true"/, last_response.body)
    assert_includes last_response.body, "los respaldos de la base de datos no la incluyen"
  end

  test "the audit log filters by area and person, and pages keep the filters" do
    AuditEvent.record!(actor: users(:owner), action: "trigger.created", subject: nil)
    AuditEvent.record!(actor: users(:maintainer), action: "trigger.paused", subject: nil)
    AuditEvent.record!(actor: users(:owner), action: "api_token.revoked", subject: nil)
    sign_in_as users(:operator)

    get "/team/audit", {"area" => "triggers", "actor" => users(:owner).id.to_s}
    assert_equal 200, last_response.status
    assert_includes last_response.body, %(<option value="triggers" selected>Disparadores</option>)
    assert_includes last_response.body, %(<option value="#{users(:owner).id}" selected>Ana Owner</option>)
    assert_includes last_response.body, "creó el disparador"
    refute_includes last_response.body, "pausó el disparador"
    refute_includes last_response.body, "revocó el token"

    get "/team/audit", {"area" => "connections", "actor" => users(:viewer).id.to_s}
    assert_includes last_response.body, "Nada con estos filtros"

    get "/team/audit", {"area" => "nope", "actor" => "0"}
    assert_equal 200, last_response.status
    assert_includes last_response.body, "pausó el disparador"

    get "/team/audit", {"page" => "9" * 30}
    assert_equal 200, last_response.status
    assert_includes last_response.body, "pausó el disparador", "a page number past six digits is the first page"
  end

  test "a maintainer sees their tokens but can't revoke another's" do
    owner_token = ApiToken.issue(user: users(:owner), name: "laptop-ana")
    sign_in_as users(:maintainer)

    get "/team/tokens"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "CI push"
    refute_includes last_response.body, "laptop-ana"
    token = api_tokens(:ci_push)
    assert_includes last_response.body, %(command="show-modal" commandfor="revoke-token-#{token.id}")
    assert_includes last_response.body, "¿Revocar CI push?"
    assert_includes last_response.body, %(<button type="submit" form="revoke-token-#{token.id}-form" data-component="button" data-variant="destructive">Revocar</button>)

    delete "/api_tokens/#{owner_token.id}", {}, SAME_ORIGIN
    assert_equal 403, last_response.status
    refute owner_token.reload.revoked?

    delete "/api_tokens/#{api_tokens(:ci_push).id}", {}, SAME_ORIGIN
    assert last_response.redirect?
    assert api_tokens(:ci_push).revoked?
  end

  test "a new token is shown once" do
    sign_in_as users(:maintainer)
    post "/api_tokens", {"name" => "deploy"}, SAME_ORIGIN
    follow_redirect!

    token = last_response.body[/col_pat_\w{24}/]
    assert_equal users(:maintainer), ApiToken.authenticate(token).user
    assert_includes last_response.body, "Copia este token ahora: no se volverá a mostrar. Para nexo-pack push, ponlo en la variable COLMENA_TOKEN."
  end

  test "the owner role can't be changed, other roles can" do
    owner = users(:owner)
    sign_in_as owner

    patch "/users/#{owner.id}", {"role" => "viewer"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "El rol Administración no se puede cambiar."
    assert owner.reload.owner?

    patch "/users/#{users(:operator).id}", {"role" => "maintainer"}, SAME_ORIGIN
    assert last_response.redirect?
    assert users(:operator).maintainer?
    assert_equal({"from" => "operator", "to" => "maintainer"}, AuditEvent.last.reload.data)
  end

  test "export returns JSON without digests or secrets" do
    maintainer = users(:maintainer)
    sign_in_as users(:owner)
    get "/users/#{maintainer.id}/export"

    assert_equal "application/json", last_response.media_type
    assert_equal %(attachment; filename="colmena-user-#{maintainer.id}.json"), last_response["content-disposition"]
    data = JSON.parse(last_response.body)
    assert_equal "mario@example.com", data.dig("user", "email_address")
    assert_equal ["CI push"], data["api_tokens"].map { it["name"] }
    %w[digest totp_secret YTSJ col_pat_CiPushTokenForMaintainer].each { refute_includes last_response.body, it }
    assert_equal "user.exported", AuditEvent.last.action
  end

  test "the owner removes a teammate but not themselves" do
    owner = users(:owner)
    sign_in_as owner

    delete "/users/#{owner.id}", {}, SAME_ORIGIN
    assert_equal 422, last_response.status

    delete "/users/#{users(:viewer).id}", {}, SAME_ORIGIN
    assert_equal "/team", URI(last_response.location).path
    assert users(:viewer).deactivated?
  end

  test "the owner issues a reset link, shown once, for anyone including themselves" do
    sign_in_as users(:owner)
    get "/team"
    assert_equal 4, last_response.body.scan("Restablecer contraseña").size
    assert_includes last_response.body, %(action="/users/#{users(:owner).id}/password_resets")

    post "/users/#{users(:operator).id}/password_resets", {}, SAME_ORIGIN
    assert_equal "/team", URI(last_response.location).path
    follow_redirect!
    link = last_response.body[%r{http://example\.org/password/reset/col_pwr_\w+}]
    assert_equal users(:operator), PasswordReset.find_usable(link.split("/").last).user
    assert_includes last_response.body, "El enlace para Olga Operator está listo. Envíaselo tú; sirve durante 60 minutes.".sub("minutes", "minutos")
    assert_includes last_response.body, "Solo se muestra una vez y sirve durante 60 minutos."
    assert_includes last_response.body, %(<meta name="turbo-cache-control" content="no-cache">)
    get "/team"
    refute_includes last_response.body, link

    post "/users/#{users(:owner).id}/password_resets", {}, SAME_ORIGIN
    assert_equal "/team", URI(last_response.location).path
    assert PasswordReset.exists?(user_id: users(:owner).id)
  end

  test "a reset link for a removed or unknown person is a 404" do
    users(:viewer).update_column(:deactivated_at, Time.current)
    sign_in_as users(:owner)

    post "/users/#{users(:viewer).id}/password_resets", {}, SAME_ORIGIN
    assert_equal 404, last_response.status
    post "/users/999999/password_resets", {}, SAME_ORIGIN
    assert_equal 404, last_response.status
    refute PasswordReset.exists?
  end

  test "only the owner issues reset links" do
    sign_in_as users(:maintainer)

    post "/users/#{users(:operator).id}/password_resets", {}, SAME_ORIGIN
    assert_equal 403, last_response.status
    refute PasswordReset.exists?
  end
end
