# frozen_string_literal: true

require "test_helper"

class AgentPagesTest < RouteTest
  PAGES = {
    "/agents" => {"es" => "Agentes", "en" => "Agents"},
    "/agents/new" => {"es" => "Sube un paquete", "en" => "Upload a package"},
    "/agents/support-triage" => {"es" => "Lo que puede hacer", "en" => "What it can do"},
    "/agents/support-triage/findings" => {"es" => "Aprobar 1.5.0", "en" => "Approve 1.5.0"},
    "/agents/support-triage/versions" => {"es" => "Volver a esta", "en" => "Roll back to this"},
    "/agents/support-triage/manifest" => {"es" => "nexo.yml de la versión 1.5.0", "en" => "nexo.yml of version 1.5.0"},
    "/agents/support-triage/connections" => {"es" => "Guardar conexiones", "en" => "Save connections"}
  }.freeze

  test "an active version whose worker can't start says so on the agent, the list and home, in es and en" do
    package = packages(:support_triage)
    stuck = {"colmena.stuck_versions" => [package.active_version_id]}
    owner = users(:owner)
    {"es" => ["No puede arrancar", "Revisar sus conexiones"], "en" => ["Can&#39;t start", "Check its connections"]}.each do |locale, (word, fix)|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/agents/#{package.name}", {}, stuck
      assert_includes last_response.body, %(data-variant="failed">#{word}</span>), locale
      assert_includes last_response.body, %(href="/agents/#{package.name}/connections?version=#{package.active_version.version}">#{fix}</a>), locale
      refute_includes last_response.body, "run-now-dialog", "no run to queue until it can start"
      get "/agents", {}, stuck
      assert_includes last_response.body, %(data-variant="failed">#{word}</span>), locale
      get "/agents/#{package.name}"
      refute_includes last_response.body, word, "no stuck version: no warning"
    end
  end

  test "the list and the overview show each agent's newest run, in es and en" do
    owner = users(:owner)
    Run.start!(version: package_versions(:triage_140), payload: {}, started_by: owner)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: owner)
    sign_in_as owner
    %w[es en].each do |locale|
      owner.update_column(:locale, locale)
      get "/agents"
      assert_includes last_response.body, %(<a href="/runs/#{run.id}" data-agents-part="last-run">)
      refute_includes last_response.body, ">#{I18n.t("agents.never", locale:)}</td>"
      get "/agents/support-triage"
      assert_includes last_response.body, %(<a href="/runs/#{run.id}" data-mono="true">#{run.label}</a>)
      assert_includes last_response.body, %(href="/runs?agent=support-triage">#{I18n.t("agents.overview.all_runs", locale:)}</a>)
    end
  end

  test "connections mark a binding that no longer passes; an operator is told who fixes a stuck agent" do
    package = packages(:support_triage)
    package_bindings(:triage_140_helpdesk).update_column(:target_id, 0)
    sign_in_as users(:owner)
    get "/agents/support-triage/connections?version=1.4.0"
    assert_includes last_response.body, "Ya no existe o ya no sirve: elige otro."
    assert_includes last_response.body, %(href="/agents/support-triage/connections?version=1.5.0">Ver la que espera, 1.5.0</a>)
    get "/agents/support-triage/connections"
    assert_includes last_response.body, %(href="/agents/support-triage/connections?version=1.4.0">Ver la activa, 1.4.0</a>)
    refute_includes last_response.body, "Falta: sin esto", "an unbound requirement only counts for the active version"

    sign_in_as users(:operator)
    get "/agents/support-triage", {}, {"colmena.stuck_versions" => [package.active_version_id]}
    assert_includes last_response.body, "Avisa a alguien con rol Administración o Mantenimiento"
  end

  test "Versions link each number to its findings" do
    sign_in_as users(:viewer)
    get "/agents/support-triage/versions"
    assert_includes last_response.body, %(<a href="/agents/support-triage/findings?version=1.3.2" data-row-list-part="title">1.3.2</a>)
  end

  test "rolling back and deleting a memory key both ask first" do
    sign_in_as users(:owner)
    get "/agents/support-triage/versions"
    id = package_versions(:triage_132).id
    assert_includes last_response.body, %(command="show-modal" commandfor="activate-#{id}-dialog">Volver a esta</button>)
    assert_match %r{id="activate-#{id}-dialog".*¿Volver a 1.3.2\?.*Volver a 1.3.2</button>}m, last_response.body

    AgentMemory.create!(package: packages(:support_triage), key: "k", value: "v", byte_size: 1, trusted: true)
    get "/agents/support-triage/memory"
    assert_includes last_response.body, %(data-action="submit->confirm#ask" data-confirm-name-param="&quot;k&quot;"), "JSON-quoted: Stimulus parses params, so 1e3 would read 1000"
    assert_includes last_response.body, %(id="delete-key-dialog")
    get "/agents/support-triage/memory/k"
    assert_includes last_response.body, %(id="delete-key-dialog")
  end

  test "Subir versión keeps the agent in the upload page's crumbs and title, in es and en" do
    owner = users(:owner)
    sign_in_as owner
    get "/agents/support-triage"
    assert_includes last_response.body, %(href="/agents/new?agent=support-triage")
    {"es" => "Sube una versión de support-triage", "en" => "Upload a version of support-triage"}.each do |locale, title|
      owner.update_column(:locale, locale)
      get "/agents/new?agent=support-triage"
      assert_includes last_response.body, title
      assert_includes last_response.body, %(<a href="/agents/support-triage">support-triage</a>)
      assert_includes last_response.body, %(<input type="hidden" name="agent" value="support-triage">)
    end
    get "/agents/new?agent=no-such-agent"
    assert_includes last_response.body, "Upload a package"
  end

  test "findings render severity styles" do
    sign_in_as users(:viewer)
    get "/agents/support-triage/findings"

    assert_equal 200, last_response.status
    body = last_response.body
    assert_includes body, %(<span data-finding-part="word" class="text-running-text">Warning</span>)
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

  test "memory findings render in es and en" do
    version = package_versions(:triage_150)
    version.findings.create!(stage: "s6", category: "new_capability", severity: "medium", path: "nexo.yml", message: "new capability since 1.4.0: memory",
      data: {"capability" => "memory", "reason" => "memory", "key" => "capabilities.memory", "from" => "1.4.0"})
    version.findings.create!(stage: "s2", category: "undeclared_memory", severity: "high", path: "workflow.rb", line: 4,
      message: "Colmena.memory is called but capabilities.memory is not true in nexo.yml", data: {})
    texts = {"es" => ["Nuevo permiso: memoria entre ejecuciones", "Usa memoria sin declararla", "El código llama a Colmena.memory"],
             "en" => ["New permission: memory between runs", "Memory used but not declared", "The code calls Colmena.memory"]}
    owner = users(:owner)
    texts.each do |locale, expected|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/agents/support-triage/findings"
      assert_equal 200, last_response.status
      expected.each { assert_includes last_response.body, it, locale }
      assert_includes last_response.body, "nexo.yml capabilities.memory"
    end
  end

  test "render in es and en" do
    version = package_versions(:triage_150)
    owner = users(:owner)
    %w[es en].each do |locale|
      owner.update_column(:locale, locale)
      sign_in_as owner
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

  test "findings show who approves, in es and en" do
    version = package_versions(:triage_150)
    texts = {
      "es" => {compared: "Comparada con 1.4.0: agrega una escritura y un sitio web.", awaits: "Tú subiste esta versión. La aprueba otra persona con rol Administración o Mantenimiento.",
               solo: "Eres la única persona con rol Administración o Mantenimiento", approved: "Aprobada por Ana Owner", self: "Autoaprobada por Ana Owner",
               check: "Autoaprobada", first: "Primera versión: agrega"},
      "en" => {compared: "Compared with 1.4.0: adds a write and a web host.", awaits: "You uploaded this version. Another owner or maintainer approves it.",
               solo: "You&#39;re the only owner or maintainer", approved: "Approved by Ana Owner", self: "Self-approved by Ana Owner",
               check: "Self-approved", first: "First version: adds"}
    }
    texts.each do |locale, text|
      [users(:owner), users(:maintainer)].each { it.update_column(:locale, locale) }

      sign_in_as users(:maintainer)
      get "/agents/support-triage/findings"
      assert_includes last_response.body, text[:compared]
      assert_includes last_response.body, text[:awaits]
      refute_includes last_response.body, %(name="reviewed"), "the uploader has no form"

      sign_in_as users(:owner)
      get "/agents/support-triage/findings"
      assert_includes last_response.body, %(name="reviewed")
      refute_includes last_response.body, text[:awaits]
      refute_includes last_response.body, text[:solo]
    end

    version.update!(status: "ready")
    get "/agents/support-triage/findings"
    assert_includes last_response.body, "I reviewed the new capabilities"

    package_versions(:triage_140).update_column(:activated_at, nil)
    packages(:support_triage).update!(active_version: nil)
    get "/agents/support-triage/findings?version=1.5.0"
    assert_includes last_response.body, texts["en"][:first]
    packages(:support_triage).update!(active_version: package_versions(:triage_140))

    version.create_acknowledgement!(user: users(:owner))
    get "/agents/support-triage/findings"
    assert_includes last_response.body, texts["en"][:approved]

    users(:maintainer).deactivate!(by: users(:owner))
    version.acknowledgement.destroy!
    version.update!(uploaded_by: users(:owner))
    # Still signed in as the owner: the locale is read on every request (the code step allows 5 a minute).
    %w[es en].each do |locale|
      users(:owner).update_column(:locale, locale)
      get "/agents/support-triage/findings"
      assert_includes last_response.body, texts[locale][:solo]
      assert_includes last_response.body, %(name="reviewed")
    end

    version.reload.create_acknowledgement!(user: users(:owner))
    %w[es en].each do |locale|
      users(:owner).update_column(:locale, locale)
      get "/agents/support-triage/findings"
      assert_includes last_response.body, texts[locale][:self]
      get "/agents/support-triage/versions"
      assert_includes last_response.body, %(data-variant="done">#{texts[locale][:check]}</span>)
    end
  end

  test "a ready version that adds capabilities reads as awaiting approval, to every role" do
    package_versions(:triage_150).update!(status: "ready")
    sign_in_as users(:viewer)
    get "/agents/support-triage/versions"

    assert_includes last_response.body, %(data-variant="waiting">Awaits approval</span>)
    refute_includes last_response.body, %(data-variant="done">Ready</span>)
  end

  test "the overview and versions lead to the step that activates a waiting version, in es and en" do
    version = package_versions(:triage_150)
    owner = users(:owner)
    words = {
      "es" => {pending: "Por activar", approve: "Revisar y aprobar", bind: "Configurar conexiones", activate: "Activar", confirm: "Activar 1.5.0"},
      "en" => {pending: "Waiting to activate", approve: "Review and approve", bind: "Set up connections", activate: "Activate", confirm: "Activate 1.5.0"}
    }
    sign_in_as owner
    words.each do |locale, text|
      owner.update_column(:locale, locale)
      version.acknowledgement&.destroy!
      version.bindings.delete_all
      version.reload

      %w[/agents/support-triage /agents/support-triage/versions].each do |path|
        get path
        assert_includes last_response.body, %(href="/agents/support-triage/findings?version=1.5.0" data-component="button" data-variant="outline" data-size="sm">#{text[:approve]}</a>), "#{locale} #{path}"
      end

      version.create_acknowledgement!(user: owner)
      get "/agents/support-triage"
      assert_includes last_response.body, text[:pending]
      assert_includes last_response.body, %(href="/agents/support-triage/connections?version=1.5.0" data-component="button" data-variant="outline" data-size="sm">#{text[:bind]}</a>)

      version.carry_bindings_over!
      %w[/agents/support-triage /agents/support-triage/versions].each do |path|
        get path
        body = last_response.body
        variant = "outline"
        assert_includes body, %(data-variant="#{variant}" data-size="sm" command="show-modal" commandfor="activate-#{version.id}-dialog">#{text[:activate]}</button>), "#{locale} #{path}"
        assert_includes body, %(id="activate-#{version.id}-dialog")
        assert_includes body, %(data-variant="primary">#{text[:confirm]}</button>)
        assert_equal 1, body.scan(%(id="activate-#{version.id}-dialog")).size, "one dialog per version"
      end
    end

    sign_in_as users(:viewer)
    get "/agents/support-triage"
    refute_includes last_response.body, "Waiting to activate", "only those who activate see it"

    version.acknowledgement.destroy!
    sign_in_as users(:maintainer)
    get "/agents/support-triage"
    assert_includes last_response.body, %(<span data-muted="true">Falta que otra persona la apruebe</span>), "the uploader waits for someone else"
    refute_includes last_response.body, "Revisar y aprobar"

    version.update_column(:status, "rejected")
    get "/agents/support-triage"
    refute_includes last_response.body, "Por activar", "a rejected version waits for nothing"
  end

  test "the overview and a run's permissions say what the agent's permissions offer, in es and en" do
    version = package_versions(:triage_140)
    run = Run.start!(version:, payload: {}, started_by: users(:owner))
    approve = version.reflection
    read_only = approve.deep_dup.tap { it["agents"][0].merge!("permissions" => "read_only", "dropped" => %w[write fetch]) }
    owner = users(:owner)
    words = {
      "es" => {asks: "Pide a una persona", runs: "Se ejecuta", never: "Nunca se ejecuta", trusted: "Con entrada confiable", approve: "Leer, escribir, web", read_only: "Leer"},
      "en" => {asks: "Asks a person", runs: "Runs", never: "Never runs", trusted: "With trusted input", approve: "Read, write, web", read_only: "Read"}
    }
    %w[es en].each do |locale|
      text = words.fetch(locale)
      owner.update_column(:locale, locale)
      sign_in_as owner
      get "/agents/support-triage"
      body = last_response.body
      assert_includes body, text[:trusted]
      assert_match %r{reply_to_ticket</span>\s*</td>\s*<td>[^<]+</td>\s*<td class="font-medium" data-label="[^"]+">#{text[:asks]}</td>\s*<td class="font-medium" data-label="[^"]+">#{text[:asks]}</td>}, body
      assert_match %r{linear.get_issue</span>\s*</td>\s*<td>MCP</td>\s*<td class="text-muted-foreground" data-label="[^"]+">#{text[:runs]}</td>\s*<td class="font-medium" data-label="[^"]+">#{text[:asks]}</td>}, body
      get "/runs/#{run.id}"
      assert_includes last_response.body, "<dd>#{text[:approve]}</dd>"

      version.update_column(:reflection, read_only)
      get "/agents/support-triage"
      body = last_response.body
      assert_match %r{reply_to_ticket</span>\s*</td>\s*<td>[^<]+</td>\s*<td data-label="[^"]+">#{text[:never]}</td>\s*<td data-label="[^"]+">#{text[:never]}</td>}, body
      assert_match %r{fetch docs.rutanorte.mx</span>\s*</td>\s*<td>Web</td>\s*<td data-label="[^"]+">#{text[:never]}</td>}, body
      assert_match %r{search_tickets</span>\s*</td>\s*<td>[^<]+</td>\s*<td class="text-muted-foreground" data-label="[^"]+">#{text[:runs]}</td>}, body
      get "/runs/#{run.id}"
      assert_includes last_response.body, "<dd>#{text[:read_only]}</dd>"
      version.update_column(:reflection, approve)
    end
  end

  test "agents list and nav" do
    sign_in_as users(:viewer)
    get "/agents"

    body = last_response.body
    assert_includes body, %(<a href="/agents" aria-current="page">Agents</a>)
    assert_includes body, %(<a href="/agents/support-triage" data-row-list-part="title">support-triage</a>)
    assert_includes body, "Read, write, web"
    assert_includes body, "Schedule and webhook"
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
    assert_includes body, "Falta que otra persona la apruebe"
    assert_includes body, "En uso"
    assert_includes body, "Retirada"
    assert_includes body, "Agrega una escritura y un sitio web"
    assert_includes body, "Agrega un servidor MCP"
    assert_includes body, %(<input type="hidden" name="_method" value="put">)
  end

  test "an empty list and an unidentified upload" do
    Package.update_all(active_version_id: nil)
    [Trigger, PackageBinding, Finding, PackageVersion, Package].each(&:delete_all)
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
    refute_includes last_response.body, %(src="/package_versions/#{version.id}/events")
  end

  test "standing approvals listed and revoked by an operator, refused for a viewer" do
    approval = StandingApproval.create!(package: packages(:support_triage), key: "mcp:linear.create_comment:*", tool: "linear.create_comment",
      created_by: users(:owner), created_at: Time.utc(2026, 12, 3, 16))
    sign_in_as users(:viewer)
    get "/agents/support-triage"
    assert_includes last_response.body, "Always approved"
    assert_includes last_response.body, "Approved by Ana Owner on Dec 3"
    refute_includes last_response.body, "/standing_approvals/"
    delete "/agents/support-triage/standing_approvals/#{approval.id}", {}, SAME_ORIGIN
    assert_equal 403, last_response.status

    sign_in_as users(:operator)
    get "/agents/support-triage"
    assert_includes last_response.body, "Aprobadas siempre"
    assert_includes last_response.body, %(action="/agents/support-triage/standing_approvals/#{approval.id}")
    delete "/agents/support-triage/standing_approvals/#{approval.id}", {}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal 0, StandingApproval.count
    follow_redirect!
    assert_includes last_response.body, "Ya no se aprueba siempre linear.create_comment."
    refute_includes last_response.body, "Aprobadas siempre"
  end

  test "the agent's page lists the input fields its active version declares as personal data" do
    owner = users(:owner)
    sign_in_as owner
    get "/agents/support-triage"
    refute_includes last_response.body, "Datos personales declarados"

    version = package_versions(:triage_140)
    version.update!(manifest: version.manifest.merge("inputs" => {"schema" => "schemas/input.json"}))
    FileUtils.mkdir_p(version.runtime_path.join("app/schemas"))
    File.write(version.runtime_path.join("app/schemas/input.json"), JSON.generate({"type" => "object", "properties" => {
      "customer" => {"type" => "object", "properties" => {"name" => {"type" => "string", "x-colmena-pii" => "NAME"},
                                                          "address" => {"type" => "string", "x-colmena-pii" => "ADDRESS"}}}
    }}))
    get "/agents/support-triage"
    assert_includes last_response.body, %(<p data-agents-part="note">Datos personales declarados: customer.name, customer.address</p>)
    owner.update_column(:locale, "en")
    get "/agents/support-triage"
    assert_includes last_response.body, "Declared personal data: customer.name, customer.address"
  end
end
