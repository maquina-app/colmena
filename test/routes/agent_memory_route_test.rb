# frozen_string_literal: true

require "test_helper"

# The agent's Memory tab: every role reads keys; owners and maintainers read a value, delete a
# key or clear them all, each with its audit event.
class AgentMemoryRouteTest < RouteTest
  VALUE = "Laura prefers WhatsApp"
  ROLES = %i[owner maintainer operator viewer].freeze

  def setup
    @package = packages(:support_triage)
    @run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    @note = AgentMemory.create!(package: @package, key: "customer_note", value: VALUE, byte_size: 1229, trusted: false, written_by_run: @run)
    @cursor = AgentMemory.create!(package: @package, key: "cursor", value: {"page" => 4}, byte_size: 10)
  end

  def manage_markup = %(commandfor="clear-memory")

  test "every role reads the list; only owners and maintainers open a value and see Delete and Clear" do
    ROLES.each do |role|
      users(role).update_column(:locale, "en")
      sign_in_as users(role)

      get "/agents/support-triage/memory"
      assert_equal 200, last_response.status, role
      body = last_response.body
      assert_includes body, "customer_note", role
      assert_includes body, "1.2 KB", role
      assert_includes body, "10 B", role
      assert_includes body, "From a webhook", role
      assert_includes body, "a deleted run", role
      assert_includes body, %(href="/runs/#{@run.id}"), role
      assert_match %r{Memory <span data-tabs-part="count" aria-hidden="true">2</span>}, body, role
      refute_includes body, "Laura", "the list never shows a value (#{role})"
      manager = %i[owner maintainer].include?(role)
      assert_equal manager, body.include?(%(href="/agents/support-triage/memory/customer_note")), role
      assert_equal manager, body.include?(manage_markup), role
      assert_equal manager, body.include?(%(aria-label="Delete cursor")), role

      get "/agents/support-triage/memory/customer_note"
      if manager
        assert_equal 200, last_response.status, role
        assert_includes last_response.body, VALUE, role
        assert_includes last_response.body, %(action="/agents/support-triage/memory/customer_note"), role
      else
        assert_equal 403, last_response.status, role
        refute_includes last_response.body, VALUE, role
      end
    end
  end

  test "a structured value is pretty JSON; an unknown or malformed key is 404" do
    sign_in_as users(:maintainer)
    get "/agents/support-triage/memory/cursor"
    assert_includes last_response.body, %(<pre data-agents-part="code">{\n  &quot;page&quot;: 4\n}</pre>)

    get "/agents/support-triage/memory/missing"
    assert_equal 404, last_response.status
    get "/agents/support-triage/memory/Bad%20Key"
    assert_equal 404, last_response.status
  end

  test "operators and viewers get 403 on both deletes, and nothing is removed" do
    %i[operator viewer].each do |role|
      sign_in_as users(role)
      delete "/agents/support-triage/memory/cursor", {}, SAME_ORIGIN
      assert_equal 403, last_response.status, role
      delete "/agents/support-triage/memory", {}, SAME_ORIGIN
      assert_equal 403, last_response.status, role
    end
    assert_equal 2, @package.memories.count
    assert_empty AuditEvent.where(action: %w[memory.deleted memory.cleared])
  end

  test "a maintainer deletes one key, audited by name; a gone key is a notice" do
    sign_in_as users(:maintainer)
    delete "/agents/support-triage/memory/customer_note", {}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal "/agents/support-triage/memory", URI(last_response.location).path
    refute AgentMemory.exists?(@note.id)
    event = AuditEvent.find_by!(action: "memory.deleted")
    assert_equal({"key" => "customer_note"}, event.data)
    follow_redirect!
    assert_includes last_response.body, "Se borró “customer_note” de la memoria."
    refute_includes last_response.body, "Laura"

    delete "/agents/support-triage/memory/customer_note", {}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "Esa clave ya no existe."
    assert_equal 1, AuditEvent.where(action: "memory.deleted").count
  end

  test "a digit-only key saved before the rule still opens and deletes" do
    legacy = AgentMemory.new(package: @package, key: "5512345678", value: "x", byte_size: 3)
    legacy.save!(validate: false)
    sign_in_as users(:maintainer)

    get "/agents/support-triage/memory/5512345678"
    assert_equal 200, last_response.status
    delete "/agents/support-triage/memory/5512345678", {}, SAME_ORIGIN
    refute AgentMemory.exists?(legacy.id)
  end

  test "an owner clears the memory behind a dialog that names the agent" do
    sign_in_as users(:owner)
    get "/agents/support-triage/memory"
    assert_includes last_response.body, "¿Vaciar la memoria de support-triage?"
    assert_includes last_response.body, "Borra las 2 claves."

    delete "/agents/support-triage/memory", {}, SAME_ORIGIN
    assert last_response.redirect?
    assert_equal 0, @package.memories.count
    assert_equal({"keys" => %w[cursor customer_note], "count" => 2}, AuditEvent.find_by!(action: "memory.cleared").data)
    follow_redirect!
    assert_includes last_response.body, "Se vació la memoria de support-triage (2 claves)."

    delete "/agents/support-triage/memory", {}, SAME_ORIGIN
    follow_redirect!
    assert_includes last_response.body, "La memoria ya estaba vacía."
    assert_equal 1, AuditEvent.where(action: "memory.cleared").count
  end

  test "a delete without a CSRF token is refused" do
    sign_in_as users(:owner)
    delete "/agents/support-triage/memory/cursor"
    assert_equal 403, last_response.status
    delete "/agents/support-triage/memory"
    assert_equal 403, last_response.status
    assert_equal 2, @package.memories.count
  end

  test "the empty state explains Colmena.memory and links to the help, in es and en" do
    AgentMemory.delete_all
    owner = users(:owner)
    sign_in_as owner
    {"es" => ["Este agente todavía no recuerda nada", "Memoria <span data-tabs-part=\"count\" aria-hidden=\"true\">0</span><span class=\"sr-only\">, 0 claves</span>"],
     "en" => ["This agent hasn&#39;t remembered anything yet", "Memory <span data-tabs-part=\"count\" aria-hidden=\"true\">0</span><span class=\"sr-only\">, 0 keys</span>"]}.each do |locale, texts|
      owner.update_column(:locale, locale)
      get "/agents/support-triage/memory"
      assert_equal 200, last_response.status
      texts.each { assert_includes last_response.body, it, locale }
      assert_includes last_response.body, %(href="/help#memory"), locale
      refute_includes last_response.body, manage_markup, "no Clear when empty (#{locale})"
    end
  end

  test "the list and key page render in es and en" do
    owner = users(:owner)
    sign_in_as owner
    {"es" => ["Guardada por", "De un webhook", "una ejecución borrada", "Vaciar memoria", "Actualizada"],
     "en" => ["Saved by", "From a webhook", "a deleted run", "Clear memory", "Updated"]}.each do |locale, (saved_by, untrusted, deleted, clear, updated)|
      owner.update_column(:locale, locale)
      get "/agents/support-triage/memory"
      [saved_by, untrusted, deleted, clear].each { assert_includes last_response.body, it, locale }
      get "/agents/support-triage/memory/cursor"
      [saved_by, updated].each { assert_includes last_response.body, it, locale }
      refute_includes last_response.body, I18n.t("agents.memory.untrusted_note", locale:), "a trusted entry needs no note"
      get "/agents/support-triage/memory/customer_note"
      assert_includes last_response.body, I18n.t("agents.memory.untrusted_note", locale:).gsub("'", "&#39;"), locale
    end
  end
end
