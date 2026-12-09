# frozen_string_literal: true

require "test_helper"

class PackageVersionTest < ColmenaTest
  ZSTD = "\x28\xB5\x2F\xFD".b

  test "each permissions mode gates tools, MCP tools and hosts as nexo_ai 0.17 does" do
    # Each row: read, write, pay, ungated, the MCP tool, the fetch host.
    assert_equal %w[runs never runs runs runs never], gates(gated_agent("read_only", "dropped" => %w[write fetch]))
    assert_equal %w[runs never runs runs runs never], gates(gated_agent("read_only")), "a reflection from before `dropped` falls back to the mode"
    assert_equal %w[runs asks asks runs runs asks], gates(gated_agent("approve", "dropped" => []))
    assert_equal %w[runs runs runs runs runs runs], gates(gated_agent("auto", "dropped" => []))
    assert_equal %w[runs never never runs never never], gates(gated_agent("ask", "dropped" => []))
    assert_equal %w[runs never asks runs asks never], gates(gated_agent("read_only", "dropped" => %w[write fetch]), untrusted: true)
    assert_equal %w[runs asks asks runs asks asks], gates(gated_agent("ask", "dropped" => []), untrusted: true)
    assert_equal %w[runs asks asks runs runs asks], gates(gated_agent("read_only"), gated_agent("approve", "dropped" => [])), "any agent that offers it wins"
    assert_equal [nil] * 6, gates
  end

  test "the uploader can't approve their own warnings; another approver can" do
    version = package_versions(:triage_150)
    version.bind!(bound_params, by: users(:owner))
    refute version.activatable?
    assert_equal :needs_second_person, version.blocker

    assert_difference -> { AuditEvent.where(action: "package.acknowledgement_refused").count }, 1 do
      refute version.acknowledge!(by: users(:maintainer))
    end
    assert_equal :own_upload, version.acknowledgement_refusal
    assert_nil version.reload.acknowledgement
    assert_equal({"reason" => "own_upload"}, AuditEvent.order(:id).last.data)

    assert version.acknowledge!(by: users(:owner))
    refute version.self_approved?
    assert_equal({"self_approved" => false}, AuditEvent.order(:id).last.data)
    assert version.reload.activatable?

    assert_no_difference -> { AuditEvent.count } do
      assert version.acknowledge!(by: users(:maintainer)), "already approved"
    end
  end

  test "a second person declines a version instead: it never activates, its status stays intake's" do
    version = package_versions(:triage_150)
    version.bind!(bound_params, by: users(:owner))
    refute version.decline!(by: users(:maintainer), reason: "no"), "its uploader can't decline it"
    refute version.reload.declined?

    assert_difference -> { AuditEvent.where(action: "package.declined").count }, 1 do
      assert version.decline!(by: users(:owner), reason: "  Pide pagar sin límite.  ")
    end
    version.reload
    assert_equal "Pide pagar sin límite.", version.decline_reason
    assert_equal users(:owner), version.declined_by
    assert_equal "needs_review", version.status
    assert_equal :declined, version.blocker
    refute version.awaiting_activation?
    refute version.approvable_by?(users(:owner))
    refute version.acknowledge!(by: users(:owner)), "a declined version can't be approved after"
    refute version.decline!(by: users(:owner)), "nor declined twice"
    refute packages(:support_triage).activate!(version, by: users(:owner))
    assert_includes AuditEvent.where(action: "package.declined").last.detail, "Pide pagar sin límite."
  end

  test "a decline's reason is encrypted, a refused decline is audited, and an approval after one is refused" do
    version = package_versions(:triage_150)
    assert_difference -> { AuditEvent.where(action: "package.decline_refused").count }, 1 do
      refute version.decline!(by: users(:maintainer))
    end
    assert_equal({"reason" => "own_upload"}, AuditEvent.where(action: "package.decline_refused").last.data)

    stale = PackageVersion.find(version.id) # an approver who loaded it before the decline landed
    assert version.decline!(by: users(:owner), reason: "secreto")
    raw = PackageVersion.connection.select_value("SELECT decline_reason FROM package_versions WHERE id = #{version.id}")
    refute_includes raw, "secreto"

    assert stale.approvable_by?(users(:owner)), "its in-memory copy still looks undecided"
    refute stale.acknowledge!(by: users(:owner)), "the decline wins inside the approval's transaction"
    assert_nil version.reload.acknowledgement
  end

  test "only the owner takes a decline back, and the version waits for a second person again" do
    version = package_versions(:triage_150)
    assert version.decline!(by: users(:owner), reason: "no")
    refute version.undo_decline!(by: users(:maintainer))
    assert version.reload.declined?

    assert_difference -> { AuditEvent.where(action: "package.decline_undone").count }, 1 do
      assert version.undo_decline!(by: users(:owner))
    end
    refute version.declined?
    assert_nil version.decline_reason
    assert_equal :needs_second_person, version.blocker
    refute version.undo_decline!(by: users(:owner)), "nothing to take back"
  end

  test "uploading a declined version's file again puts it back in review" do
    body = ZSTD + "declined"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    version.update_columns(package_id: packages(:support_triage).id, version: "1.6.0", status: "needs_review",
      declined_at: Time.current, declined_by_id: users(:owner).id)

    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    assert_equal version, again
    assert again.reopened
    refute again.declined?
    assert AuditEvent.where(action: "package.decline_undone").last.data["uploaded_again"]
  end

  test "uploading the same bytes again makes you an uploader, who can't approve or decline it" do
    body = ZSTD + "co-uploaded"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    version.update_columns(package_id: packages(:support_triage).id, version: "1.6.0", status: "needs_review")
    mia = User.create!(name: "Mia", email_address: "mia@example.com", role: "maintainer", password: PASSWORD)

    assert_difference -> { AuditEvent.where(action: "package.uploaded", subject: version).count }, 1 do
      2.times { assert_equal version, PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer)) }
    end
    PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    assert_equal [users(:maintainer).id], version.co_uploaders.pluck(:user_id), "the first uploader isn't added"

    refute version.approvable_by?(users(:maintainer))
    refute version.acknowledge!(by: users(:maintainer))
    refute version.decline!(by: users(:maintainer))
    refute version.approvable_by?(users(:owner)), "another approver (mia) is left"
    assert version.approvable_by?(mia)

    mia.update_column(:role, "operator")
    assert version.acknowledge!(by: users(:owner)), "with nobody else, the owner self-approves"
    assert version.reload.self_approved?
  end

  test "the same bytes uploaded by two people at once make the second an uploader too" do
    body = ZSTD + "raced"
    digest = Digest::SHA256.hexdigest(body)
    raced = false
    # The other upload lands right after this one looked for the digest. (Between the uniqueness
    # check and the insert can't be staged: the insert's savepoint would roll the other row back.)
    race = lambda do |*, payload|
      next if raced || !payload[:sql].match?(/SELECT .*"package_versions"\."digest" = /)

      raced = true
      PackageVersion.create!(digest:, byte_size: body.bytesize, uploaded_by: users(:owner))
    end
    version = ActiveSupport::Notifications.subscribed(race, "sql.active_record") do
      PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    end

    assert raced
    assert_equal users(:owner), version.uploaded_by
    assert_equal [users(:maintainer).id], version.co_uploaders.pluck(:user_id)
    assert version.uploaded_by?(users(:maintainer)), "so they can't approve it"
  end

  test "approving, then uploading the same bytes again, isn't a self-approval" do
    body = ZSTD + "approved-then-uploaded"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    version.update_columns(package_id: packages(:support_triage).id, version: "1.6.0", status: "needs_review")
    assert version.acknowledge!(by: users(:owner))
    refute version.self_approved?

    travel 1.minute
    PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    assert version.reload.uploaded_by?(users(:owner))
    refute version.self_approved?, "the upload came after the approval"
  end

  test "someone else's upload of a declined file leaves the decline standing" do
    body = ZSTD + "declined-by-owner"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:operator))
    version.update_columns(package_id: packages(:support_triage).id, version: "1.6.0", status: "needs_review",
      declined_at: Time.current, declined_by_id: users(:owner).id)

    PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    assert version.reload.declined?, "a maintainer who didn't upload it can't lift the owner's decline"
    refute AuditEvent.exists?(action: "package.decline_undone")

    PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    refute version.reload.declined?, "an owner's upload asks for a review again"
  end

  test "a decline keeps at most MAX_DECLINE_REASON characters" do
    version = package_versions(:triage_150)
    assert version.decline!(by: users(:owner), reason: "x" * 600)
    assert_equal PackageVersion::MAX_DECLINE_REASON, version.reload.decline_reason.size
  end

  test "a ready version that adds a capability needs a second person; one that adds nothing doesn't" do
    version = package_versions(:triage_150)
    version.update!(status: "ready")
    version.bind!(bound_params, by: users(:owner))
    assert version.needs_second_person?
    assert_equal :needs_second_person, version.blocker

    version.update!(manifest: package_versions(:triage_140).manifest)
    refute version.needs_second_person?
    assert version.activatable?
    refute version.acknowledge!(by: users(:owner))
    assert_equal :not_needed, version.acknowledgement_refusal
    assert packages(:support_triage).activate!(version, by: users(:maintainer))
  end

  test "a first version needs a second person when it declares anything" do
    package = Package.create!(name: "first-agent")
    version = PackageVersion.create!(package:, version: "0.1.0", digest: "f" * 64, byte_size: 10, status: "ready",
      manifest: {"capabilities" => {"read" => ["search"]}}, uploaded_by: users(:maintainer))
    assert version.needs_second_person?

    version.update!(manifest: {"name" => "first-agent"})
    refute version.needs_second_person?
  end

  test "a solo owner approves their own upload, recorded as self-approved" do
    users(:maintainer).deactivate!(by: users(:owner))
    version = package_versions(:triage_150)
    version.update!(uploaded_by: users(:owner))
    version.bind!(bound_params, by: users(:owner))

    assert version.approvable_by?(users(:owner))
    assert version.acknowledge!(by: users(:owner))
    assert version.reload.self_approved?
    event = AuditEvent.where(action: "package.warnings_acknowledged").last
    assert_equal({"self_approved" => true}, event.data)

    users(:operator).update!(role: "maintainer")
    assert version.reload.activatable?, "decided once, at approval"
  end

  test "an owner who has another approver can't approve their own upload" do
    version = package_versions(:triage_150)
    version.update!(uploaded_by: users(:owner))

    refute version.approvable_by?(users(:owner))
    refute version.acknowledge!(by: users(:owner))
    assert_equal :own_upload, version.acknowledgement_refusal
    assert version.approvable_by?(users(:maintainer))
  end

  test "of two approvals at once, the database keeps one" do
    version = package_versions(:triage_150)
    assert_nil version.acknowledgement
    WarningAcknowledgement.create!(package_version_id: version.id, user: users(:owner))

    assert_no_difference -> { AuditEvent.where(action: "package.warnings_acknowledged").count } do
      assert version.acknowledge!(by: users(:owner))
    end
    assert_equal 1, WarningAcknowledgement.where(package_version: version).count
    assert_equal users(:owner), version.acknowledgement.user
  end

  test "a version that ran before activates again without an approval" do
    retired = package_versions(:triage_132)
    retired.update!(status: "needs_review")
    refute retired.needs_second_person?
    assert retired.activatable?
    assert packages(:support_triage).activate!(retired, by: users(:maintainer))
  end

  test "a maintainer can't change the provider" do
    version = package_versions(:triage_150)

    assert_no_difference -> { PackageBinding.count } do
      assert_difference -> { AuditEvent.where(action: "package.binding_refused").count }, 1 do
        refute version.bind!(bound_params.merge("provider_config_id" => "999999"), by: users(:maintainer))
      end
      refute version.bind!(bound_params.merge("model" => ""), by: users(:maintainer)), "a blank model differs from the kept one"
    end
    assert_equal "Solo quien tiene el rol Administración elige el proveedor del modelo.", I18n.with_locale(:es) { version.binding_errors["provider_config_id"] }
    assert_equal({"reason" => "provider_owner_only"}, AuditEvent.where(action: "package.binding_refused").last.data)
  end

  test "a maintainer's save copies the active version's provider as theirs, pointing at the owner's" do
    version = package_versions(:triage_150)

    assert version.bind!(bound_params.except("provider_config_id", "model"), by: users(:maintainer))
    provider = version.bindings.find_by!(kind: "provider")
    assert_equal [provider_configs(:openai), "gpt-5-mini", users(:maintainer), package_bindings(:triage_140_model)],
      [provider.target, provider.model, provider.bound_by, provider.copied_from]
    assert version.bindings_complete?
    event = AuditEvent.where(action: "package.bindings_updated").last
    assert_equal({"count" => 3, "provider_copied_from" => "1.4.0"}, event.data)
    assert_equal "Model provider copied from 1.4.0, as the owner chose it", I18n.with_locale(:en) { event.detail }
    assert_equal "Proveedor del modelo copiado de 1.4.0, como lo eligió quien tiene el rol Administración", I18n.with_locale(:es) { event.detail }

    assert version.bind!(bound_params.merge("provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5-mini"), by: users(:maintainer)),
      "the same values aren't a change"
    provider = version.bindings.find_by!(kind: "provider")
    assert_equal [users(:maintainer), package_bindings(:triage_140_model)], [provider.bound_by, provider.copied_from]
    assert_equal({"count" => 3}, AuditEvent.where(action: "package.bindings_updated").last.data, "nothing copied this time")
  end

  test "a copy of the owner's provider counts only while it matches the row it copies" do
    version = package_versions(:triage_150)
    version.bind!(bound_params.except("provider_config_id", "model"), by: users(:maintainer))
    copy = version.bindings.find_by!(kind: "provider")

    copy.model = "gpt-5"
    refute copy.valid?
    assert_equal [:owner_only], copy.errors.details[:target].map { it[:error] }

    package_versions(:triage_140).bind!(bound_params, by: users(:owner))
    assert_nil copy.reload.copied_from, "rebinding the source clears the link"
    refute version.reload.bindings_complete?
  end

  test "saving the source's other connections keeps its copies linked" do
    version = package_versions(:triage_150)
    version.bind!(bound_params.except("provider_config_id", "model"), by: users(:maintainer))
    origin = package_bindings(:triage_140_model)

    assert package_versions(:triage_140).bind!({"mcp" => {"linear" => ""}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}, by: users(:maintainer))

    assert_equal origin, version.bindings.find_by!(kind: "provider").copied_from
    assert PackageBinding.exists?(origin.id), "the unchanged provider row stays in place"
    assert version.reload.bindings_complete?
  end

  test "a copy of a copy points at the owner's row and names its version" do
    version = package_versions(:triage_150)
    version.bind!(bound_params.except("provider_config_id", "model"), by: users(:maintainer))
    next_version = PackageVersion.create!(package: packages(:support_triage), version: "1.6.0", digest: "e" * 64, byte_size: 10,
      status: "ready", manifest: version.manifest, uploaded_by: users(:maintainer))
    packages(:support_triage).update!(active_version: version)

    assert next_version.bind!(bound_params.except("provider_config_id", "model"), by: users(:maintainer))
    assert_equal package_bindings(:triage_140_model), next_version.bindings.find_by!(kind: "provider").copied_from
    assert_equal "1.4.0", AuditEvent.where(action: "package.bindings_updated").last.data["provider_copied_from"]
  end

  test "a provider binding made by a maintainer is invalid" do
    version = package_versions(:triage_140)
    binding = package_bindings(:triage_140_model)
    binding.bound_by = users(:maintainer)
    refute binding.valid?
    assert_equal [:owner_only], binding.errors.details[:target].map { it[:error] }

    binding.save!(validate: false)
    refute version.reload.bindings_complete?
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

  test "a host a tool reaches with ctx.http counts as added even when both sides were reflected" do
    tools = {"agents" => [{"tools" => [{"name" => "search_tickets", "capability" => "read"}]}]}
    newer = package_versions(:triage_150)
    newer.update!(reflection: tools)
    package_versions(:triage_140).update!(reflection: tools)

    diff = newer.diff_against(package_versions(:triage_140))

    assert_equal ["status.linear.app"], diff.added_hosts
    assert_empty diff.removed_hosts
  end

  test "bindings complete requires every requirement" do
    version = package_versions(:triage_150)
    assert_equal [%w[provider model], %w[mcp linear], %w[secret HELPDESK_TOKEN]], version.requirements.map { [it.kind, it.name] }
    refute version.bindings_complete?

    assert version.bind!({"provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5", "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}, by: users(:owner))
    refute version.bindings_complete?, "linear is unbound"

    assert version.bind!(bound_params, by: users(:owner))
    assert version.bindings_complete?

    secrets(:slack_bot).destroy!
    refute version.reload.bindings_complete?, "a deleted target no longer counts"
  end

  test "bind refuses wrong targets and a blank model" do
    version = package_versions(:triage_150)

    refute version.bind!(bound_params.merge("model" => " "), by: users(:owner))
    assert_equal({"model" => "No puede quedar vacío."}, I18n.with_locale(:es) { version.binding_errors.transform_values { I18n.t("errors.messages.blank") } })

    refute version.bind!(bound_params.merge("secrets" => {"HELPDESK_TOKEN" => secrets(:openai_key).id.to_s}), by: users(:owner))
    assert version.binding_errors.key?("secrets[HELPDESK_TOKEN]")

    refute version.bind!(bound_params.merge("mcp" => {"linear" => mcp_servers(:files).id.to_s}), by: users(:owner))
    assert version.binding_errors.key?("mcp[linear]"), "an unapproved stdio command"

    refute version.bind!(bound_params.merge("provider_config_id" => "999999"), by: users(:owner))
    assert version.binding_errors.key?("provider_config_id")
    assert_empty version.bindings
  end

  test "bind replaces the rows and records the audit event" do
    version = package_versions(:triage_150)

    assert_difference -> { AuditEvent.where(action: "package.bindings_updated").count }, 1 do
      assert version.bind!(bound_params, by: users(:owner))
    end
    assert_equal 3, version.bindings.count
    assert version.bind!(bound_params.merge("mcp" => {"linear" => ""}), by: users(:owner))
    assert_equal %w[model HELPDESK_TOKEN], version.bindings.order(:id).pluck(:requirement)
  end

  test "a binding save that changes a row restarts the version's worker; an unchanged one doesn't" do
    broadcaster = Colmena::Broadcaster.new
    supervisors = broadcaster.subscribe("supervisors")
    version = package_versions(:triage_140)

    assert version.bind!(bound_params.merge("model" => "gpt-5-mini"), by: users(:owner), broadcaster:)
    assert_nil supervisors.pop(timeout: 0), "the same bindings again"

    assert version.bind!(bound_params.merge("model" => "qwen3:4b"), by: users(:owner), broadcaster:)
    assert_equal({reconfigure: [version.id]}, supervisors.pop(timeout: 0))
    assert version.bind!(bound_params.merge("model" => "qwen3:4b", "mcp" => {"linear" => ""}), by: users(:owner), broadcaster:)
    assert_equal({reconfigure: [version.id]}, supervisors.pop(timeout: 0), "a dropped row")
  end

  test "an unconfirmed save that would interrupt runs is held back with their count" do
    broadcaster = Colmena::Broadcaster.new
    supervisors = broadcaster.subscribe("supervisors")
    version = package_versions(:triage_140)
    runs(:held_refund)
    Run.start!(version:, payload: {}, started_by: users(:owner), broadcaster:).update!(status: "running")
    Run.start!(version:, payload: {}, started_by: users(:owner), broadcaster:).update!(status: "done")

    assert_no_difference -> { AuditEvent.where(action: "package.bindings_updated").count } do
      refute version.bind!(bound_params.merge("model" => "qwen3:4b"), by: users(:owner), confirmed: false, broadcaster:)
    end
    assert_equal Run::Stake.new(waiting: 1, running: 1), version.interruptions
    assert_empty version.binding_errors
    assert_equal "gpt-5-mini", version.bindings.find_by!(kind: "provider").model
    assert_nil supervisors.pop(timeout: 0)

    assert version.bind!(bound_params.merge("model" => "gpt-5-mini"), by: users(:owner), confirmed: false, broadcaster:), "no change, no restart"
    assert_nil version.interruptions

    assert version.bind!(bound_params.merge("model" => "qwen3:4b"), by: users(:owner), broadcaster:)
    assert_nil version.interruptions
    assert_equal({reconfigure: [version.id]}, supervisors.pop(timeout: 0))
  end

  test "an unconfirmed save goes ahead when no run is in the version's worker" do
    version = package_versions(:triage_150)
    Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner), broadcaster: Colmena::Broadcaster.new).update!(status: "suspended")

    assert version.bind!(bound_params, by: users(:owner), confirmed: false)
    assert_nil version.interruptions
    assert version.bindings_complete?
  end

  test "a new version with the active version's requirements carries its bindings over" do
    version = package_versions(:triage_150)

    assert version.carry_bindings_over!
    assert version.bindings_complete?
    provider = version.bindings.find_by!(kind: "provider")
    assert_equal [provider_configs(:openai), "gpt-5-mini", users(:maintainer), package_bindings(:triage_140_model)],
      [provider.target, provider.model, provider.bound_by, provider.copied_from]
    assert_equal [mcp_servers(:github), secrets(:slack_bot)], version.bindings.where.not(kind: "provider").order(:kind).map(&:target)
    event = AuditEvent.where(action: "package.bindings_updated").last
    assert_equal [users(:maintainer), {"count" => 3, "carried_from" => "1.4.0"}], [event.actor, event.data]
    assert_equal "Connections carried over from 1.4.0, which asks for the same ones", I18n.with_locale(:en) { event.detail }
    assert_equal "Conexiones copiadas de 1.4.0, que pide las mismas", I18n.with_locale(:es) { event.detail }

    refute version.carry_bindings_over!, "it has bindings now"
    package_versions(:triage_140).bind!(bound_params, by: users(:owner))
    refute version.reload.bindings_complete?, "the copied provider stops counting once the owner's row changes"
  end

  test "a new version whose requirements changed isn't bound for it" do
    version = package_versions(:triage_150)
    version.update!(manifest: version.manifest.merge("secrets" => %w[HELPDESK_TOKEN SLACK_TOKEN]))

    assert_no_difference -> { PackageBinding.count } do
      refute version.carry_bindings_over!
      refute package_versions(:triage_140).carry_bindings_over!, "the active version itself"
    end
    refute version.bindings_complete?
  end

  test "a change to a bound provider, MCP token or secret restarts the workers bound to it" do
    broadcaster = Colmena::Broadcaster.new
    supervisors = broadcaster.subscribe("supervisors")
    both = [package_versions(:triage_132).id, package_versions(:triage_140).id].sort

    assert_equal both, PackageBinding.reconfigure_workers!(provider_configs(:openai), broadcaster:)
    assert_equal({reconfigure: both}, supervisors.pop(timeout: 0))
    assert_equal both, PackageBinding.reconfigure_workers!(secrets(:slack_bot), broadcaster:)
    assert_equal [], PackageBinding.reconfigure_workers!(secrets(:openai_key), broadcaster:), "a provider key is bound through its config"
  end

  test "form bindings pre-fill from the active version until some are saved" do
    version = package_versions(:triage_150)
    assert_equal package_bindings(:triage_140_linear), version.form_bindings[%w[mcp linear]]

    version.bind!(bound_params.merge("mcp" => {"linear" => ""}), by: users(:owner))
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

  test "the same bytes again recheck a version rejected only for what the host couldn't do" do
    body = ZSTD + "host bound"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    version.update!(status: "rejected", step_states: {"unpack" => "ok", "install" => "fail"})
    version.findings.create!(stage: "s4", category: "install_failed", severity: "high", path: "Gemfile.lock", message: "bundle install failed")
    version.findings.create!(stage: "s3", category: "Nexo/Style", severity: "low", path: "agent.rb", message: "a warning")

    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    assert_equal ["uploaded", "todo"], [again.status, again.step_state("install")]
    event = AuditEvent.find_by!(action: "package.rechecked", subject: version)
    assert_equal [users(:owner), {"reasons" => ["install_failed"]}], [event.actor, event.data]

    again.update!(status: "rejected")
    again.findings.create!(stage: "s3", category: "Nexo/NoEval", severity: "critical", path: "agent.rb", line: 1, message: "eval runs code")
    assert_equal "rejected", PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer)).status, "a blocking finding in the code still stands"
  end

  test "the same bytes are checked again at most once per cooldown" do
    body = ZSTD + "stuck"
    version = PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer))
    stuck = -> { version.reload.update!(status: "rejected", step_states: {"unpack" => "fail"}) }
    stuck.call
    version.findings.create!(stage: "s0", category: "cell_timeout", severity: "high", path: ".", message: "The cell ran for more than 120 seconds")
    assert_equal "uploaded", PackageVersion.receive!(io: StringIO.new(body), by: users(:maintainer)).status

    stuck.call
    again = PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
    assert_equal "rejected", again.status
    assert again.recheck_too_soon
    assert_equal 1, AuditEvent.where(action: "package.rechecked", subject: version).count

    travel PackageVersion::RECHECK_COOLDOWN + 1.second do
      again = PackageVersion.receive!(io: StringIO.new(body), by: users(:owner))
      assert_equal "uploaded", again.status
      refute again.recheck_too_soon
    end
  end

  test "one person queues at most INTAKES_PER_HOUR intakes an hour" do
    PackageVersion::INTAKES_PER_HOUR.times { AuditEvent.record!(actor: users(:maintainer), action: "package.uploaded", subject: nil) }

    refused = PackageVersion.receive!(io: StringIO.new(ZSTD + "one more"), by: users(:maintainer))
    refute refused.persisted?
    assert_equal [:too_many_uploads], refused.errors.details[:package].map { it[:error] }
    assert_equal 429, refused.refusal_status
    assert PackageVersion.receive!(io: StringIO.new(ZSTD + "one more"), by: users(:owner)).persisted?, "another person has their own budget"

    travel 1.hour + 1.second do
      assert PackageVersion.receive!(io: StringIO.new(ZSTD + "one more"), by: users(:maintainer)).persisted?
    end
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
    assert_equal "Adds a tool under “network” and a web host", I18n.with_locale(:en) { diff.sentence }
    assert_equal "Agrega una herramienta bajo «network» y un sitio web", I18n.with_locale(:es) { diff.sentence }
  end

  test "versions show what blocks them" do
    assert_equal :active, package_versions(:triage_140).blocker
    assert package_versions(:triage_132).activatable?
    assert package_versions(:triage_132).retired?

    package_versions(:triage_150).update_column(:status, "rejected")
    assert_equal :blocked, package_versions(:triage_150).blocker
  end

  private

  GATED = %w[read write pay ungated].freeze

  def gated_agent(permissions, **extra)
    {"class" => "A", "permissions" => permissions, "mcp" => [{"name" => "linear", "allow" => ["get_issue"]}], "fetch_allow" => ["docs.acme.mx"],
     "tools" => GATED.map { {"name" => "#{it}_tool", "capability" => it} }}.merge(extra.transform_keys(&:to_s))
  end

  def gates(*agents, untrusted: false)
    version = PackageVersion.new(reflection: {"agents" => agents})
    GATED.map { version.tool_gate(it, "#{it}_tool", untrusted:) } + [version.mcp_gate("linear", untrusted:), version.host_gate("docs.acme.mx", untrusted:)]
  end

  def bound_params
    {"provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
     "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}
  end
end
