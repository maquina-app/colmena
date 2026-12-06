# frozen_string_literal: true

require "test_helper"

class AgentPagesTest < RouteTest
  PAGES = {
    "/agents" => {"es" => "Agentes", "en" => "Agents"},
    "/agents/new" => {"es" => "Sube un paquete", "en" => "Upload a package"},
    "/agents/support-triage" => {"es" => "Lo que puede hacer", "en" => "What it can do"},
    "/agents/support-triage/findings" => {"es" => "Seguir a activación", "en" => "Continue to activation"},
    "/agents/support-triage/versions" => {"es" => "Volver a esta", "en" => "Roll back to this"},
    "/agents/support-triage/manifest" => {"es" => "nexo.yml de la versión 1.5.0", "en" => "nexo.yml of version 1.5.0"},
    "/agents/support-triage/connections" => {"es" => "Guardar conexiones", "en" => "Save connections"}
  }.freeze

  test "findings render severity styles" do
    sign_in_as users(:viewer)
    get "/agents/support-triage/findings"

    assert_equal 200, last_response.status
    body = last_response.body
    assert_includes body, %(<span data-finding-part="word" class="text-attention">Warning</span>)
    assert_includes body, %(<span data-finding-part="word" class="text-muted-foreground">Note</span>)
    assert_includes body, "New write permission: update_ticket_status"
    assert_includes body, "Not in 1.4.0."
    assert_includes body, "nexo.yml capabilities.write"
    assert_includes body, "tools/reply_to_ticket.rb:18"
    refute_includes body, "Continue to activation", "a viewer can't acknowledge"
    assert body.index("New write permission") < body.index("New web host"), "medium before info"

    findings(:new_write).update!(severity: "high")
    get "/agents/support-triage/findings"
    assert_includes last_response.body, %(<span data-finding-part="word" class="text-destructive">Blocks</span>)
  end

  test "render in es and en" do
    version = package_versions(:triage_150)
    maintainer = users(:maintainer)
    %w[es en].each do |locale|
      maintainer.update_column(:locale, locale)
      sign_in_as maintainer
      PAGES.each do |path, text|
        get path
        assert_equal 200, last_response.status, "#{locale} #{path}"
        assert_includes last_response.body, %(<html lang="#{locale}"), path
        assert_includes last_response.body, text.fetch(locale), "#{locale} #{path}"
      end
      get "/package_versions/#{version.id}"
      assert_equal 200, last_response.status
      assert_includes last_response.body, {"es" => "Por revisar", "en" => "Needs review"}.fetch(locale)
      assert_includes last_response.body, "support-triage-1.5.0.nexo"
    end
  end

  test "agents list and nav" do
    sign_in_as users(:viewer)
    get "/agents"

    body = last_response.body
    assert_includes body, %(<a href="/agents" aria-current="page">Agents</a>)
    assert_includes body, %(<a href="/agents/support-triage" data-row-list-part="title">support-triage</a>)
    assert_includes body, "Read, write, web"
    assert_includes body, "No trigger"
    assert_includes body, "nexo-pack push --to http://example.org"
    refute_includes body, "Upload package", "viewers don't upload"
    refute_includes body, %(href="/agents/support-triage/connections)

    get "/agents/new"
    assert_equal 403, last_response.status
  end

  test "versions show checks, changes and what each version needs" do
    sign_in_as users(:maintainer)
    get "/agents/support-triage/versions"

    body = last_response.body
    assert_includes body, "2 avisos"
    assert_includes body, "Primera versión"
    assert_includes body, "Avisos sin aceptar"
    assert_includes body, "En uso"
    assert_includes body, "Retirada"
    assert_includes body, "Agrega una escritura y un sitio web"
    assert_includes body, "Agrega un servidor MCP"
    assert_includes body, %(<input type="hidden" name="_method" value="put">)
  end

  test "an empty list and an unidentified upload" do
    Package.update_all(active_version_id: nil)
    [PackageBinding, Finding, PackageVersion, Package].each(&:delete_all)
    sign_in_as users(:owner)
    get "/agents"
    assert_includes last_response.body, "Aún no hay agentes"

    version = PackageVersion.receive!(io: StringIO.new("\x28\xB5\x2F\xFDbytes".b), by: users(:owner))
    get "/package_versions/#{version.id}"
    assert_includes last_response.body, "Paquete sin identificar"
    assert_includes last_response.body, "Revisando"

    version.findings.create!(stage: "s0", category: "archive", severity: "critical", path: ".", message: "The package is truncated")
    version.update!(status: "rejected")
    get "/package_versions/#{version.id}"
    assert_includes last_response.body, "The package is truncated"
    refute_includes last_response.body, "turbo-stream-source"
  end
end
