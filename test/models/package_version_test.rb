# frozen_string_literal: true

require "test_helper"

class PackageVersionTest < ColmenaTest
  ZSTD = "\x28\xB5\x2F\xFD".b

  test "not activatable with unacknowledged warnings" do
    version = package_versions(:triage_150)
    version.bind!(bound_params, by: users(:maintainer))

    refute version.activatable?
    assert_equal :unacknowledged, version.blocker

    assert version.acknowledge!(by: users(:maintainer))
    assert version.reload.activatable?
  end

  test "a finding message with a stray placeholder is shown as written" do
    finding = package_versions(:triage_150).findings.build(stage: "s2", category: "some_cop", severity: "low",
      path: "tools/x.rb", message: "tool %{evil} reads ENV")

    assert_equal "tool %{evil} reads ENV", finding.headline
  end

  test "a stdio server that lost its approval leaves bindings incomplete" do
    version = package_versions(:triage_140)
    assert version.bindings_complete?

    package_bindings(:triage_140_linear).update_columns(target_type: "McpServer", target_id: mcp_servers(:files).id)
    refute version.reload.bindings_complete?
  end

  test "a finished version redraws every step, a checking one only the step named" do
    version = package_versions(:triage_150)
    assert_equal PackageVersion::STEPS, version.steps_to_show("unpack")

    version.status = "checking"
    assert_equal ["unpack"], version.steps_to_show("unpack")
    assert_empty version.steps_to_show(nil)
  end

  test "diff lists new capabilities" do
    diff = package_versions(:triage_150).diff_against(package_versions(:triage_140))

    assert_includes diff.added_capabilities, ["write", "update_ticket_status"]
    assert_equal ["status.linear.app"], diff.added_hosts
    assert_empty diff.removed_capabilities
    assert_empty diff.added_mcp
    assert_equal "Agrega una escritura y un sitio web", I18n.with_locale(:es) { diff.sentence }
    assert_equal "Adds a write and a web host", I18n.with_locale(:en) { diff.sentence }
  end

  test "diff reads reflection only when both sides have one" do
    newer = package_versions(:triage_150)
    newer.update!(reflection: {"agents" => [{"tools" => [{"name" => "search_tickets", "capability" => "read"}]}]})

    diff = newer.diff_against(package_versions(:triage_140))

    assert_equal [["write", "reply_to_ticket"]], diff.removed_capabilities
    assert_equal ["linear"], diff.removed_mcp
    assert_equal "Sin cambios de capacidades", I18n.with_locale(:es) { package_versions(:triage_140).diff_against(package_versions(:triage_140)).sentence }
  end

  test "bindings complete requires every requirement" do
    version = package_versions(:triage_150)
    assert_equal [%w[provider model], %w[mcp linear], %w[secret HELPDESK_TOKEN]], version.requirements.map { [it.kind, it.name] }
    refute version.bindings_complete?

    assert version.bind!({"provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5", "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}, by: users(:maintainer))
    refute version.bindings_complete?, "linear is unbound"

    assert version.bind!(bound_params, by: users(:maintainer))
    assert version.bindings_complete?

    secrets(:slack_bot).destroy!
    refute version.reload.bindings_complete?, "a deleted target no longer counts"
  end

  test "bind refuses wrong targets and a blank model" do
    version = package_versions(:triage_150)

    refute version.bind!(bound_params.merge("model" => " "), by: users(:maintainer))
    assert_equal({"model" => "No puede quedar vacío."}, I18n.with_locale(:es) { version.binding_errors.transform_values { I18n.t("errors.messages.blank") } })

    refute version.bind!(bound_params.merge("secrets" => {"HELPDESK_TOKEN" => secrets(:openai_key).id.to_s}), by: users(:maintainer))
    assert version.binding_errors.key?("secrets[HELPDESK_TOKEN]")

    refute version.bind!(bound_params.merge("mcp" => {"linear" => mcp_servers(:files).id.to_s}), by: users(:maintainer))
    assert version.binding_errors.key?("mcp[linear]"), "an unapproved stdio command"

    refute version.bind!(bound_params.merge("provider_config_id" => "999999"), by: users(:maintainer))
    assert version.binding_errors.key?("provider_config_id")
    assert_empty version.bindings
  end

  test "bind replaces the rows and records the audit event" do
    version = package_versions(:triage_150)

    assert_difference -> { AuditEvent.where(action: "package.bindings_updated").count }, 1 do
      assert version.bind!(bound_params, by: users(:maintainer))
    end
    assert_equal 3, version.bindings.count
    assert version.bind!(bound_params.merge("mcp" => {"linear" => ""}), by: users(:maintainer))
    assert_equal %w[model HELPDESK_TOKEN], version.bindings.order(:id).pluck(:requirement)
  end

  test "form bindings pre-fill from the active version until some are saved" do
    version = package_versions(:triage_150)
    assert_equal package_bindings(:triage_140_linear), version.form_bindings[%w[mcp linear]]

    version.bind!(bound_params.merge("mcp" => {"linear" => ""}), by: users(:maintainer))
    assert_nil version.form_bindings[%w[mcp linear]]
  end

  test "receive stores the bytes by digest and refuses anything else" do
    body = ZSTD + "package bytes"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))

    assert version.persisted?
    assert_equal Digest::SHA256.hexdigest(body), version.digest
    assert_equal body.bytesize, version.byte_size
    assert_equal body, File.binread(version.path)
    assert_equal "uploaded", version.status
    assert AuditEvent.exists?(action: "package.uploaded", subject: version)

    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    assert_equal version, again
    refute again.previously_new_record?

    assert_equal [:empty_package], PackageVersion.receive!(io: StringIO.new(""), by: users(:maintainer)).errors.details[:package].map { it[:error] }
    assert_equal [:not_a_package], PackageVersion.receive!(io: StringIO.new("PK\x03\x04zip"), by: users(:maintainer)).errors.details[:package].map { it[:error] }
  end

  test "the same bytes again recheck a version whose intake never finished, and only that" do
    body = ZSTD + "interrupted"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    version.update!(status: "rejected", step_states: {"unpack" => "fail"})
    version.findings.create!(stage: "s0", category: "cell_timeout", severity: "high", path: ".", message: "The cell ran for more than 120 seconds")

    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))

    assert_equal version, again
    assert_equal ["uploaded", "todo"], [again.status, again.step_state("unpack")]

    again.findings.delete_all
    again.findings.create!(stage: "s3", category: "Nexo/NoEval", severity: "critical", path: "agent.rb", line: 1, message: "eval runs code")
    again.update!(status: "rejected")

    assert_equal "rejected", PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer)).status
  end

  test "the same bytes again recheck a version the sandbox couldn't run" do
    body = ZSTD + "unconfined"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    version.update!(status: "rejected", step_states: {"unpack" => "fail"})
    version.findings.create!(stage: "s0", category: "sandbox_unavailable", severity: "high", path: ".", message: Intake::Cell::UNAVAILABLE)

    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))

    assert_equal ["uploaded", "todo"], [again.status, again.step_state("unpack")]
  end

  test "a copy that fails halfway leaves no partial file" do
    broken = StringIO.new(ZSTD + "bytes")
    def broken.read(length = nil, *) = (length == PackageVersion::CHUNK) ? raise(Errno::ENOSPC) : super

    assert_raises(Errno::ENOSPC) { PackageVersion.receive!(io: broken, by: users(:maintainer)) }
    assert_empty Dir.glob(PackageVersion.storage.join("*.part").to_s)
  end

  test "a capability that isn't one of ours is named as written" do
    version = package_versions(:triage_150)
    version.reflection = {"agents" => [{"tools" => [{"name" => "probe", "capability" => "network"}]}]}
    diff = version.diff_against(package_versions(:triage_140))

    assert_equal [%w[network probe]], diff.added_capabilities
    assert_equal "Adds a tool under “network”", I18n.with_locale(:en) { diff.sentence }
    assert_equal "Agrega una herramienta bajo «network»", I18n.with_locale(:es) { diff.sentence }
  end

  test "versions show what blocks them" do
    assert_equal :active, package_versions(:triage_140).blocker
    assert package_versions(:triage_132).activatable?
    assert package_versions(:triage_132).retired?

    package_versions(:triage_150).update_column(:status, "rejected")
    assert_equal :blocked, package_versions(:triage_150).blocker
  end

  private

  def bound_params
    {"provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
     "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}
  end
end
