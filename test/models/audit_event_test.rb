# frozen_string_literal: true

require "test_helper"

class AuditEventTest < ColmenaTest
  test "records actor and subject" do
    event = AuditEvent.record!(actor: users(:owner), action: "user.role_changed", subject: users(:viewer),
      data: {from: "viewer", to: "operator"})

    assert_equal users(:owner), event.reload.actor
    assert_equal users(:viewer), event.subject
    assert_equal({"from" => "viewer", "to" => "operator"}, event.data)
    assert_equal :note, event.state
  end

  test "package approvals and refusals read in es and en" do
    version = package_versions(:triage_150)
    # A minute apart: a repeated refusal within one is recorded once.
    record = ->(action, data) do
      travel 61.seconds
      AuditEvent.record!(actor: users(:maintainer), action:, subject: version, data:)
    end
    cases = {
      record.call("package.warnings_acknowledged", {self_approved: true}) =>
        {"es" => ["Mario Maintainer aprobó support-triage-1.5.0", "Autoaprobada: nadie más podía aprobar"],
         "en" => ["Mario Maintainer approved support-triage-1.5.0", "Self-approved: no one else could approve"]},
      record.call("package.warnings_acknowledged", {self_approved: false}) =>
        {"es" => ["Mario Maintainer aprobó support-triage-1.5.0", nil], "en" => ["Mario Maintainer approved support-triage-1.5.0", nil]},
      record.call("package.acknowledgement_refused", {reason: "own_upload"}) =>
        {"es" => ["Se rechazó que Mario Maintainer aprobara support-triage-1.5.0", "La subió esa persona; la aprueba otra persona con rol Administración o Mantenimiento"],
         "en" => ["Mario Maintainer was refused approving support-triage-1.5.0", "They uploaded it; another owner or maintainer approves it"]},
      record.call("package.acknowledgement_refused", {reason: "not_needed"}) =>
        {"es" => ["Se rechazó que Mario Maintainer aprobara support-triage-1.5.0", "No necesitaba aprobación"],
         "en" => ["Mario Maintainer was refused approving support-triage-1.5.0", "It didn't need an approval"]},
      record.call("package.activation_refused", {reason: "needs_second_person", version: "1.5.0"}) =>
        {"es" => ["Se rechazó que Mario Maintainer activara support-triage-1.5.0", "Falta que otra persona la apruebe"],
         "en" => ["Mario Maintainer was refused activating support-triage-1.5.0", "Needs a second person's approval"]},
      record.call("package.binding_refused", {reason: "provider_owner_only"}) =>
        {"es" => ["Se rechazó que Mario Maintainer cambiara el proveedor del modelo de support-triage-1.5.0", "Solo quien tiene el rol Administración elige el proveedor del modelo"],
         "en" => ["Mario Maintainer was refused changing the model provider of support-triage-1.5.0", "Only the owner sets the model provider"]}
    }
    cases.each do |event, locales|
      locales.each do |locale, (sentence, detail)|
        I18n.with_locale(locale) do
          assert_equal sentence, event.sentence
          detail ? assert_equal(detail, event.detail) : assert_nil(event.detail)
        end
      end
      assert_equal event.action.end_with?("_refused") ? :fail : :note, event.state
    end
  end

  test "memory deletions read in es and en, as removals" do
    package = packages(:support_triage)
    deleted = AuditEvent.record!(actor: users(:maintainer), action: "memory.deleted", subject: package, data: {key: "cursor"})
    keys = 23.times.map { "k#{it.to_s.rjust(2, "0")}" }
    cleared = AuditEvent.record!(actor: users(:owner), action: "memory.cleared", subject: package, data: {keys:, count: keys.size})
    shown = keys.first(20).join(", ")
    {"es" => ["Mario Maintainer borró “cursor” de la memoria de support-triage", "Ana Owner vació la memoria de support-triage (23 claves)", "#{shown} y 3 más"],
     "en" => ["Mario Maintainer deleted “cursor” from support-triage's memory", "Ana Owner cleared support-triage's memory (23 keys)", "#{shown} and 3 more"]}.each do |locale, (one, all, detail)|
      I18n.with_locale(locale) do
        assert_equal [one, nil], [deleted.sentence, deleted.detail]
        assert_equal [all, detail], [cleared.sentence, cleared.detail]
      end
    end
    assert_equal [:note, :note], [deleted.state, cleared.state], "a choice someone made, not a failure"
  end

  test "only failures read as failures, and an expired sign-in waits on a person" do
    record = ->(action) { AuditEvent.record!(actor: users(:owner), action:, subject: users(:owner)).state }
    assert_equal :fail, record.call("sign_in.locked")
    assert_equal :wait, record.call("mcp_server.sign_in_expired")
    assert_equal :note, record.call("api_token.revoked")
    assert_equal :note, record.call("user.deactivated")
  end

  test "every action belongs to exactly one audit log area" do
    assert_equal AuditEvent::ACTIONS.sort, AuditEvent::AREAS.values.flatten.sort
  end

  test "an unknown action raises" do
    assert_raises(ArgumentError) { AuditEvent.record!(actor: nil, action: "user.hacked", subject: nil) }
  end

  test "recent pages newest first" do
    3.times { AuditEvent.record!(actor: nil, action: "sign_in.failures", subject: users(:viewer)) }
    first_page, more = AuditEvent.recent(page: 1, per: 2)
    second_page, last = AuditEvent.recent(page: 2, per: 2)

    assert_equal 2, first_page.size
    assert more
    assert_equal 1, second_page.size
    refute last
    assert_equal :fail, first_page.first.state
  end

  test "a repeated refusal is recorded once a minute per actor and subject" do
    version = package_versions(:triage_150)
    3.times { refute version.decline!(by: users(:maintainer)) }
    assert_equal 1, AuditEvent.where(action: "package.decline_refused").count

    refute version.acknowledge!(by: users(:maintainer))
    assert_equal 1, AuditEvent.where(action: "package.acknowledgement_refused").count, "another action counts apart"

    travel 61.seconds
    refute version.decline!(by: users(:maintainer))
    assert_equal 2, AuditEvent.where(action: "package.decline_refused").count
    assert_equal :fail, AuditEvent.where(action: "package.decline_refused").last.state
  end
end
