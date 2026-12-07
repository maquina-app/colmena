# frozen_string_literal: true

require "test_helper"

# The opt-in LLM review: the owner's select on Team → Instance, and its findings on the Findings tab.
class LlmReviewRouteTest < RouteTest
  test "the owner turns the review on (audited by key name); a maintainer gets 403" do
    owner = users(:owner)
    config = provider_configs(:openai)
    sign_in_as owner

    patch "/settings", {"team_name" => "Equipo Maquina", "default_locale" => "es", "llm_review_provider_config_id" => config.id.to_s}, SAME_ORIGIN
    assert_equal 422, last_response.status, "a provider with no default model can't review"
    assert_includes last_response.body, "Ese proveedor no tiene modelo predeterminado"
    assert_nil Setting.current.reload.llm_review_provider_config_id

    config.update_column(:default_model, "gpt-4.1-mini")

    patch "/settings", {"team_name" => "Equipo Maquina", "default_locale" => "es", "llm_review_provider_config_id" => config.id.to_s}, SAME_ORIGIN

    assert_predicate last_response, :redirect?
    assert_equal config, Setting.current.llm_review_provider_config
    event = AuditEvent.where(action: "settings.updated").last
    assert_equal({"changed" => ["llm_review_provider_config_id"]}, event.data)

    patch "/settings", {"team_name" => "Equipo Maquina", "default_locale" => "es", "llm_review_provider_config_id" => "999999"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_equal config, Setting.current.reload.llm_review_provider_config

    config.update_column(:default_model, nil)
    patch "/settings", {"team_name" => "Colmena", "default_locale" => "es", "llm_review_provider_config_id" => config.id.to_s}, SAME_ORIGIN
    assert_predicate last_response, :redirect?, "a provider that lost its model doesn't block the other settings"
    assert_equal "Colmena", Setting.current.reload.team_name
    get "/team/instance"
    assert_includes last_response.body, "Ese proveedor no tiene modelo predeterminado", "the field says reviews can't run"

    sign_in_as users(:maintainer)
    patch "/settings", {"llm_review_provider_config_id" => ""}, SAME_ORIGIN
    assert_equal 403, last_response.status
    assert_equal config, Setting.current.reload.llm_review_provider_config
  end

  test "the instance page offers Off and each provider, in es and en" do
    owner = users(:owner)
    sign_in_as owner
    {"es" => "OpenAI (sin modelo predeterminado)", "en" => "OpenAI (no default model)"}.each do |locale, label|
      owner.update_column(:locale, locale)
      get "/team/instance"
      assert_includes last_response.body, %(<option value="#{provider_configs(:openai).id}" disabled>#{label}</option>), "a provider with no default model can't be picked"
    end
    provider_configs(:openai).update_column(:default_model, "gpt-4.1-mini")

    {"es" => ["Revisión con LLM", "Desactivada", "Envía a este proveedor el nexo.yml"], "en" => ["LLM review", "Off", "nexo.yml, intent and tool files to this provider"]}.each do |locale, texts|
      owner.update_column(:locale, locale)
      get "/team/instance"

      assert_equal 200, last_response.status
      texts.each { assert_includes last_response.body, it }
      assert_includes last_response.body, %(<option value="#{provider_configs(:openai).id}">OpenAI (gpt-4.1-mini)</option>)
      assert_equal 1, last_response.body.scan(%(data-variant="primary")).size, "one primary button"
    end
  end

  test "deleting the provider config turns the review off" do
    config = provider_configs(:openai)
    config.update_column(:default_model, "gpt-4.1-mini")
    Setting.current.update!(llm_review_provider_config: config)

    config.remove!(by: users(:owner))

    assert_nil Setting.current.reload.llm_review_provider_config_id
  end

  test "a review finding shows the model's message and where it came from, in es and en" do
    viewer = users(:viewer)
    version = findings(:new_write).package_version
    version.findings.create!(stage: "s7", category: "intent_mismatch", severity: "medium", path: "tools/reply_to_ticket.rb", line: 12,
      message: "Replies to every ticket, but the intent says it only drafts.", data: {"source" => "llm"})
    sign_in_as viewer

    {"es" => ["La intención y el código no coinciden", "De la revisión con LLM.", "Aviso"],
     "en" => ["The intent and the code don&#39;t match", "From the LLM review.", "Warning"]}.each do |locale, (headline, label, word)|
      viewer.update_column(:locale, locale)
      get "/agents/support-triage/findings"

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<strong data-finding-part="headline">#{headline}</strong>)
      assert_includes last_response.body, %(<p data-finding-part="detail">Replies to every ticket, but the intent says it only drafts. #{label}</p>)
      assert_includes last_response.body, word
      assert_includes last_response.body, "tools/reply_to_ticket.rb:12"
    end
  end

  test "the intake trace shows the review step only when the version has it, in es and en" do
    viewer = users(:viewer)
    version = findings(:new_write).package_version
    provider_configs(:openai).update_column(:default_model, "gpt-4.1-mini")
    Setting.current.update!(llm_review_provider_config: provider_configs(:openai))
    sign_in_as viewer

    get "/package_versions/#{version.id}"
    refute_includes last_response.body, "intake-step-review", "a version checked without the review"

    version.update!(step_states: version.step_states.merge("review" => "ok"))
    {"es" => ["Revisar contra su intención", "Con OpenAI; el código solo va a tu proveedor"],
     "en" => ["Review against its intent", "With OpenAI, sources stay in your provider"]}.each do |locale, texts|
      viewer.update_column(:locale, locale)
      get "/package_versions/#{version.id}"

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(id="intake-step-review")
      texts.each { assert_includes last_response.body, it }
    end
  end
end
