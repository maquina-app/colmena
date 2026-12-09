# frozen_string_literal: true

require "test_helper"

class AgentsRouteTest < RouteTest
  test "operator cannot activate" do
    sign_in_as users(:operator)
    put "/agents/support-triage/active_version", {"version" => "1.3.2"}, SAME_ORIGIN

    assert_equal 403, last_response.status
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    patch "/agents/support-triage/bindings", {"version" => "1.5.0", "model" => "x"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    get "/agents/support-triage/connections"
    assert_equal 403, last_response.status
  end

  test "activate requires bindings" do
    sign_in_as users(:owner)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    assert last_response.redirect?
    assert package_versions(:triage_150).reload.acknowledgement
    assert AuditEvent.exists?(action: "package.warnings_acknowledged", actor: users(:owner), subject: package_versions(:triage_150))

    put "/agents/support-triage/active_version", {"version" => "1.5.0"}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal "/agents/support-triage/versions", URI(last_response.location).path
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version
    follow_redirect!
    assert_includes last_response.body, "No se puede activar 1.5.0. Faltan conexiones."
  end

  test "bindings prefill from active version" do
    sign_in_as users(:maintainer)
    get "/agents/support-triage/connections"

    assert_equal 200, last_response.status
    body = last_response.body
    assert_includes body, %(<input type="hidden" name="version" value="1.5.0">)
    assert_includes body, %(<option value="#{provider_configs(:openai).id}" selected>OpenAI</option>)
    assert_includes body, %(<option value="#{mcp_servers(:github).id}" selected>github</option>)
    assert_includes body, %(<option value="#{secrets(:slack_bot).id}" selected>slack-bot, …9f2a</option>)
    assert_includes body, %(value="gpt-5-mini")
    assert_includes body, "Necesita herramientas y salida estructurada."
    refute_includes body, %(>files</option>), "an unapproved stdio server isn't offered"
  end

  test "saving bindings then activating and rolling back" do
    sign_in_as users(:owner)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    patch "/agents/support-triage/bindings", binding_params, SAME_ORIGIN
    assert last_response.redirect?
    assert_equal "/agents/support-triage/connections?version=1.5.0", last_response.location.sub(%r{\Ahttp://[^/]+}, "")
    assert package_versions(:triage_150).bindings_complete?

    put "/agents/support-triage/active_version", {"version" => "1.5.0"}, SAME_ORIGIN
    assert_equal package_versions(:triage_150), packages(:support_triage).reload.active_version

    put "/agents/support-triage/active_version", {"version" => "1.4.0"}, SAME_ORIGIN
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version
    assert_equal %w[package.activated package.rolled_back], AuditEvent.where(action: %w[package.activated package.rolled_back]).order(:id).pluck(:action)
  end

  test "a save that would interrupt runs asks first, then saves with confirm" do
    runs(:held_refund)
    Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner)).update!(status: "running")
    sign_in_as users(:owner)
    params = binding_params.merge("version" => "1.4.0")

    patch "/agents/support-triage/bindings", params, SAME_ORIGIN
    assert_equal 422, last_response.status
    body = last_response.body
    assert_includes body, "Guardar reinicia el proceso del agente de la versión 1.4.0 e interrumpe 1 ejecución que espera a una persona y 1 ejecución en curso."
    assert_includes body, %(<input type="hidden" name="confirm" value="1">)
    assert_includes body, ">Guardar e interrumpir</button>"
    assert_includes body, %(value="gpt-5"), "the typed values stay"
    assert_equal "gpt-5-mini", package_versions(:triage_140).bindings.find_by!(kind: "provider").model

    users(:owner).update_column(:locale, "en")
    patch "/agents/support-triage/bindings", params, SAME_ORIGIN
    assert_includes last_response.body, "Saving restarts the agent&#39;s process for version 1.4.0 and interrupts 1 run waiting for a person and 1 run in progress."
    assert_includes last_response.body, ">Save and interrupt</button>"

    patch "/agents/support-triage/bindings", params.merge("confirm" => "1"), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal "gpt-5", package_versions(:triage_140).bindings.find_by!(kind: "provider").model
    follow_redirect!
    assert_includes last_response.body, "Connections saved. The agent&#39;s process restarted, interrupting 1 run waiting for a person and 1 run in progress."
  end

  test "a save with no run at stake doesn't ask" do
    sign_in_as users(:owner)
    get "/agents/support-triage/connections?version=1.4.0"
    refute_includes last_response.body, %(name="confirm")

    patch "/agents/support-triage/bindings", binding_params.merge("version" => "1.4.0"), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal "gpt-5", package_versions(:triage_140).bindings.find_by!(kind: "provider").model
  end

  test "a blank model re-renders the form with the error" do
    sign_in_as users(:owner)
    patch "/agents/support-triage/bindings", binding_params.merge("model" => ""), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(<p data-field-part="error" id="binding-model-error">No puede quedar vacío.</p>)
    assert_includes last_response.body, %(<option value="#{mcp_servers(:github).id}" selected>github</option>)
    assert_empty package_versions(:triage_150).bindings
  end

  test "acknowledging is refused for a version that doesn't need it and a second post is a no-op" do
    sign_in_as users(:owner)
    post "/agents/support-triage/acknowledgements", {"version" => "1.4.0", "reviewed" => "1"}, SAME_ORIGIN
    assert last_response.redirect?
    assert_nil package_versions(:triage_140).acknowledgement
    follow_redirect!
    assert_includes last_response.body, "Solo una versión con avisos o capacidades nuevas necesita aprobación."
    assert AuditEvent.exists?(action: "package.acknowledgement_refused", data: {reason: "not_needed"})

    2.times { post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN }
    assert_equal 1, WarningAcknowledgement.where(package_version: package_versions(:triage_150)).count
    assert_equal 1, AuditEvent.where(action: "package.warnings_acknowledged").count
  end

  test "acknowledging needs the reviewed box, whatever the form says" do
    sign_in_as users(:maintainer)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0"}, SAME_ORIGIN

    assert_equal "/agents/support-triage/findings?version=1.5.0", last_response.location.sub(%r{\Ahttp://[^/]+}, "")
    assert_nil package_versions(:triage_150).reload.acknowledgement
    follow_redirect!
    assert_includes last_response.body, "Marca la casilla para confirmar que revisaste los avisos."
  end

  test "an operator cannot upload a package" do
    sign_in_as users(:operator)
    file = Rack::Test::UploadedFile.new(StringIO.new("\x28\xB5\x2F\xFDbytes".b), "application/octet-stream", original_filename: "agent.nexo")

    assert_no_difference -> { PackageVersion.count } do
      post "/packages", {"package" => file}, SAME_ORIGIN
    end
    assert_equal 403, last_response.status
  end

  test "the same file again re-runs an intake the host turned down, and says when the result stands" do
    bytes = "\x28\xB5\x2F\xFDsame file".b
    upload = -> { post "/packages", {"package" => Rack::Test::UploadedFile.new(StringIO.new(bytes), "application/octet-stream", original_filename: "agent.nexo")}, SAME_ORIGIN }
    maintainer = users(:maintainer)
    sign_in_as maintainer
    upload.call
    version = PackageVersion.find_by!(digest: Digest::SHA256.hexdigest(bytes))
    version.update!(status: "rejected")
    version.findings.create!(stage: "s4", category: "install_failed", severity: "high", path: "Gemfile.lock", message: "bundle install failed")

    upload.call
    assert_equal "/package_versions/#{version.id}", last_response.location.sub(%r{\Ahttp://[^/]+}, "")
    assert_equal "uploaded", version.reload.status

    version.update!(status: "rejected")
    version.findings.create!(stage: "s3", category: "Nexo/NoEval", severity: "critical", path: "agent.rb", message: "eval runs code")
    {"es" => "Este archivo ya se había subido y su resultado sigue vigente.", "en" => "This file was uploaded before, and its result still stands."}.each do |locale, text|
      maintainer.update_column(:locale, locale)
      upload.call
      follow_redirect!
      assert_includes last_response.body, text
      assert_equal "rejected", version.reload.status
    end
  end

  test "bindings save without a provider, and a model needs one" do
    sign_in_as users(:owner)
    patch "/agents/support-triage/bindings", binding_params.merge("provider_config_id" => "", "model" => ""), SAME_ORIGIN
    assert last_response.redirect?
    assert_equal %w[linear HELPDESK_TOKEN], package_versions(:triage_150).bindings.order(:id).pluck(:requirement)

    patch "/agents/support-triage/bindings", binding_params.merge("provider_config_id" => ""), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(id="binding-provider-error">No puede quedar vacío.</p>)
    assert_includes last_response.body, %(value="gpt-5")
  end

  test "unknown agents and versions are 404" do
    sign_in_as users(:viewer)
    get "/agents/nobody"
    assert_equal 404, last_response.status
    get "/agents/support-triage/findings?version=9.9.9"
    assert_equal 404, last_response.status
    get "/agents/support-triage/findings?version=1.4.0"
    assert_equal 200, last_response.status
  end

  test "a maintainer can't approve their own upload" do
    maintainer = users(:maintainer)
    {"es" => "Tú subiste 1.5.0, así que otra persona con rol Administración o Mantenimiento tiene que aprobarla.",
     "en" => "You uploaded 1.5.0, so another owner or maintainer has to approve it."}.each do |locale, text|
      maintainer.update_column(:locale, locale)
      sign_in_as maintainer
      post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN

      assert_equal "/agents/support-triage/versions", URI(last_response.location).path
      follow_redirect!
      assert_includes last_response.body, text
    end
    assert_nil package_versions(:triage_150).reload.acknowledgement
    assert_equal 1, AuditEvent.where(action: "package.acknowledgement_refused", actor: maintainer).count, "the repeat within a minute isn't recorded"
  end

  test "an owner approves a maintainer's upload" do
    sign_in_as users(:owner)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    follow_redirect!

    assert_includes last_response.body, "Aprobaste 1.5.0."
    assert_equal users(:owner), package_versions(:triage_150).reload.acknowledgement.user
  end

  test "approving a version that is otherwise ready opens its Activate dialog on Versions" do
    sign_in_as users(:owner)
    package_versions(:triage_150).bind!(binding_params, by: users(:owner))
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    assert_equal "/agents/support-triage/versions?activate=1.5.0", last_response.location.sub(%r{\Ahttp://[^/]+}, "")
    follow_redirect!

    assert_match %r{<dialog data-component="dialog" id="activate-#{package_versions(:triage_150).id}-dialog"[^>]* open data-dialog-open="modal">}, last_response.body
    refute_match %r{id="activate-#{package_versions(:triage_132).id}-dialog"[^>]* open[ >]}, last_response.body
  end

  test "an owner declines a maintainer's upload with a reason, shown on its findings" do
    sign_in_as users(:owner)
    get "/agents/support-triage/findings"
    assert_includes last_response.body, %(id="decline-dialog")
    assert_includes last_response.body, "Lo que podrá hacer 1.5.0"
    assert_includes last_response.body, "Nueva en 1.5.0"

    post "/agents/support-triage/declines", {"version" => "1.5.0", "reason" => "Escribe tickets sin revisar."}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "Rechazaste 1.5.0: no se activará."
    assert_includes last_response.body, %(data-variant="failed">No aprobada</span>)

    get "/agents/support-triage/findings"
    assert_includes last_response.body, "Motivo: “Escribe tickets sin revisar.”"
    refute_includes last_response.body, %(id="decline-dialog")
    assert package_versions(:triage_150).reload.declined?
  end

  test "the owner takes a decline back from Findings; a maintainer can't" do
    package_versions(:triage_150).decline!(by: users(:owner))
    sign_in_as users(:maintainer)
    get "/agents/support-triage/findings"
    assert_includes last_response.body, "sube el mismo archivo otra vez"
    refute_includes last_response.body, "Deshacer el rechazo"
    delete "/agents/support-triage/declines", {"version" => "1.5.0"}, SAME_ORIGIN
    assert package_versions(:triage_150).reload.declined?

    sign_in_as users(:owner)
    get "/agents/support-triage/findings"
    assert_includes last_response.body, "Deshacer el rechazo"
    delete "/agents/support-triage/declines", {"version" => "1.5.0"}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "1.5.0 vuelve a esperar que otra persona la revise."
    refute package_versions(:triage_150).reload.declined?
  end

  test "the uploader and an operator can't decline" do
    sign_in_as users(:maintainer)
    post "/agents/support-triage/declines", {"version" => "1.5.0"}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "No puedes rechazar 1.5.0"
    refute package_versions(:triage_150).reload.declined?

    sign_in_as users(:operator)
    post "/agents/support-triage/declines", {"version" => "1.5.0"}, SAME_ORIGIN
    assert_equal 403, last_response.status
  end

  test "a maintainer can't change the provider" do
    maintainer = users(:maintainer)
    {"es" => "Solo quien tiene el rol Administración elige el proveedor del modelo.", "en" => "Only the owner sets the model provider."}.each do |locale, text|
      maintainer.update_column(:locale, locale)
      sign_in_as maintainer
      patch "/agents/support-triage/bindings", binding_params, SAME_ORIGIN

      assert_equal 422, last_response.status
      assert_includes last_response.body, %(<p data-field-part="error" id="binding-provider-error">#{text}</p>)
      assert_equal 1, last_response.body.scan(text).size, "the error, not the hint too"
      assert_includes last_response.body, %(<option value="#{provider_configs(:openai).id}" selected>OpenAI</option>), "the kept provider, not the one sent"
    end
    assert_empty package_versions(:triage_150).bindings
    assert_equal 1, AuditEvent.where(action: "package.binding_refused").count, "the repeat within a minute isn't recorded"
  end

  test "a maintainer saves connections and keeps the owner's provider, as a copy" do
    sign_in_as users(:maintainer)
    patch "/agents/support-triage/bindings", binding_params.except("provider_config_id", "model"), SAME_ORIGIN

    assert last_response.redirect?
    provider = package_versions(:triage_150).bindings.find_by!(kind: "provider")
    assert_equal [provider_configs(:openai).id, "gpt-5-mini", users(:maintainer), package_bindings(:triage_140_model)],
      [provider.target_id, provider.model, provider.bound_by, provider.copied_from]
  end

  test "an owner binds a provider" do
    sign_in_as users(:owner)
    patch "/agents/support-triage/bindings", binding_params, SAME_ORIGIN

    assert last_response.redirect?
    provider = package_versions(:triage_150).bindings.find_by!(kind: "provider")
    assert_equal ["gpt-5", users(:owner)], [provider.model, provider.bound_by]
  end

  test "a maintainer sees the provider read-only" do
    maintainer = users(:maintainer)
    {"es" => "Solo quien tiene el rol Administración elige el proveedor del modelo.", "en" => "Only the owner sets the model provider."}.each do |locale, text|
      maintainer.update_column(:locale, locale)
      sign_in_as maintainer
      get "/agents/support-triage/connections"

      body = last_response.body
      assert_includes body, %(id="binding-provider" name="provider_config_id" disabled aria-describedby="binding-provider-hint")
      assert_includes body, %(<p data-field-part="hint" id="binding-provider-hint">#{text}</p>)
      assert_match(/id="binding-model" name="model"[^>]* disabled/, body)
    end

    sign_in_as users(:owner)
    get "/agents/support-triage/connections"
    refute_includes last_response.body, " disabled"
  end

  test "a maintainer's read-only provider shows the one their save keeps" do
    package_versions(:triage_150).bind!(binding_params.except("provider_config_id", "model"), by: users(:owner))
    sign_in_as users(:maintainer)
    get "/agents/support-triage/connections"

    assert_includes last_response.body, %(<option value="#{provider_configs(:openai).id}" selected>OpenAI</option>), "the active version's provider, which a save copies"
    assert_match(/id="binding-model" name="model" type="text" value="gpt-5-mini"[^>]* disabled/, last_response.body)
  end

  test "with no model provider the connections page says where to add one" do
    PackageBinding.where(kind: "provider").delete_all
    ProviderConfig.delete_all
    sign_in_as users(:owner)
    get "/agents/support-triage/connections"
    assert_includes last_response.body, %(Aún no hay proveedor de modelo. <a href="/connections">Agrega uno en Conexiones, Proveedores de modelo</a>)

    users(:owner).update_column(:locale, "en")
    get "/agents/support-triage/connections"
    assert_includes last_response.body, %(No model provider yet. <a href="/connections">Add one in Connections, Model providers</a>)

    sign_in_as users(:maintainer)
    get "/agents/support-triage/connections"
    assert_includes last_response.body, "Pide a quien tiene el rol Administración que agregue uno en Conexiones."
    refute_includes last_response.body, "Agrega uno en Conexiones"
  end

  test "activating a version that waits for a second person names the reason" do
    owner = users(:owner)
    {"es" => "No se puede activar 1.5.0. Falta que otra persona la apruebe.", "en" => "1.5.0 can&#39;t be activated. Needs a second person&#39;s approval."}.each do |locale, text|
      owner.update_column(:locale, locale)
      sign_in_as owner
      put "/agents/support-triage/active_version", {"version" => "1.5.0"}, SAME_ORIGIN
      follow_redirect!
      assert_includes last_response.body, text
    end
    assert_equal 1, AuditEvent.where(action: "package.activation_refused").count, "the repeat within a minute isn't recorded"
  end

  private

  def binding_params
    {"version" => "1.5.0", "provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
     "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}
  end
end
