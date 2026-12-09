# frozen_string_literal: true

require "test_helper"

class PackageTest < ColmenaTest
  test "activate writes audit and switches" do
    package = packages(:support_triage)
    version = package_versions(:triage_150)
    version.bind!({"provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
      "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}, by: users(:owner))
    assert version.acknowledge!(by: users(:owner))

    freeze_time do
      assert package.activate!(version, by: users(:maintainer))

      assert_equal version, package.reload.active_version
      assert_equal Time.current, version.reload.activated_at
    end
    event = AuditEvent.order(:id).last
    assert_equal "package.activated", event.action
    assert_equal version, event.subject
    assert_equal({"version" => "1.5.0", "from" => "1.4.0"}, event.data)
    assert_equal "Mario Maintainer activó support-triage-1.5.0", I18n.with_locale(:es) { event.sentence }
    assert_equal "Antes: 1.4.0", I18n.with_locale(:es) { event.detail }
  end

  test "activating a retired version records rollback" do
    package = packages(:support_triage)
    retired = package_versions(:triage_132)

    assert package.activate!(retired, by: users(:owner))

    assert_equal retired, package.reload.active_version
    event = AuditEvent.order(:id).last
    assert_equal "package.rolled_back", event.action
    assert_equal({"version" => "1.3.2", "from" => "1.4.0"}, event.data)
    assert_equal "Ana Owner rolled back to support-triage-1.3.2", I18n.with_locale(:en) { event.sentence }
  end

  test "a version that is not activatable changes nothing but records the refusal" do
    package = packages(:support_triage)

    refute package.activate!(package_versions(:triage_150), by: users(:maintainer))
    refute package.activate!(package_versions(:triage_140), by: users(:maintainer))

    assert_equal package_versions(:triage_140), package.reload.active_version
    events = AuditEvent.where(action: "package.activation_refused").order(:id)
    assert_equal [{"reason" => "needs_second_person", "version" => "1.5.0"}], events.map(&:data), "activating the active version again records nothing"
    assert_equal :fail, events.first.state
    assert_equal "Falta que otra persona la apruebe", I18n.with_locale(:es) { events.first.detail }
  end

  test "a version of another package is refused without an event" do
    other = Package.create!(name: "other-agent")

    assert_no_difference -> { AuditEvent.count } do
      refute other.activate!(package_versions(:triage_150), by: users(:owner))
    end
  end

  test "status for the agents list" do
    package = packages(:support_triage)
    assert_equal %w[done active], package.status
    assert_equal %w[failed cant_start], package.status([package.active_version_id]), "its worker can't be configured"
    assert_equal %w[done active], package.status([package.active_version_id + 1000])
    assert_equal package_versions(:triage_150), package.default_version

    package.update!(active_version: nil)
    assert_equal %w[waiting needs_review], package.status, "rosa: a person must review it"
    package_versions(:triage_150).update!(declined_at: Time.current)
    assert_equal %w[failed declined], package.status
    package_versions(:triage_150).update!(declined_at: nil, status: "rejected")
    assert_equal %w[failed rejected], package.status
  end
end
