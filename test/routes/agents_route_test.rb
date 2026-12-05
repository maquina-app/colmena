# frozen_string_literal: true

require "test_helper"

class AgentsRouteTest < RouteTest
  test "operator cannot activate" do
    sign_in_as users(:operator)
    put "/agents/support-triage/active_version", {"version" => "1.3.2"}, SAME_ORIGIN

    assert_equal 403, last_response.status
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    patch "/agents/support-triage/bindings", {"version" => "1.5.0", "model" => "x"}, SAME_ORIGIN
    assert_equal 403, last_response.status
    get "/agents/support-triage/connections"
    assert_equal 403, last_response.status
  end

  test "activate requires bindings" do
    sign_in_as users(:maintainer)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0"}, SAME_ORIGIN
    assert last_response.redirect?
    assert package_versions(:triage_150).reload.acknowledgement

    put "/agents/support-triage/active_version", {"version" => "1.5.0"}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal "/agents/support-triage/versions", URI(last_response.location).path
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version
    follow_redirect!
    assert_includes last_response.body, "No se puede activar 1.5.0: Faltan conexiones."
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
    sign_in_as users(:maintainer)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0"}, SAME_ORIGIN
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

  test "a blank model re-renders the form with the error" do
    sign_in_as users(:maintainer)
    patch "/agents/support-triage/bindings", binding_params.merge("model" => ""), SAME_ORIGIN

    assert_equal 422, last_response.status
    assert_includes last_response.body, %(<p data-field-part="error" id="binding-model-error">No puede quedar vacío.</p>)
    assert_includes last_response.body, %(<option value="#{mcp_servers(:github).id}" selected>github</option>)
    assert_empty package_versions(:triage_150).bindings
  end

  test "acknowledging is refused for ready or rejected versions and a second post is a no-op" do
    sign_in_as users(:maintainer)
    post "/agents/support-triage/acknowledgements", {"version" => "1.4.0"}, SAME_ORIGIN
    assert last_response.redirect?
    assert_nil package_versions(:triage_140).acknowledgement

    2.times { post "/agents/support-triage/acknowledgements", {"version" => "1.5.0"}, SAME_ORIGIN }
    assert_equal 1, WarningAcknowledgement.where(package_version: package_versions(:triage_150)).count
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

  private

  def binding_params
    {"version" => "1.5.0", "provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
     "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}
  end
end
