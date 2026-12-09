# frozen_string_literal: true

require "test_helper"

class PipelineTest < ColmenaTest
  # The install step's seam: answers the scripted findings ([] when installed).
  Installer = Struct.new(:findings) do
    def call(_version) = findings
  end

  def setup
    @closing = []
  end

  def teardown
    @closing.each(&:close)
  end

  test "clean version comes out ready" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    worker = fake_worker(FakeWorker.reflection_for(manifest))
    version = upload

    status = pipeline(version, manifest:, reflector: worker.reflector).call

    assert_equal "ready", status
    version.reload
    assert_equal "ready", version.status
    assert_equal "release-notes", version.package.name
    assert_equal "1.0.0", version.version
    assert_equal "Triages new Linear issues and drafts customer replies.", version.package.description
    assert_equal PackageVersion::STEPS.to_h { [it, "ok"] }, version.step_states
    assert_equal [{"type" => "reflect"}], worker.requests
    assert version.reflection
    assert_empty version.findings
    assert version.checked_at
  end

  test "undeclared tool is rejected" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    reflection = FakeWorker.reflection_for(manifest)
    reflection["agents"][0]["tools"] << {"name" => "delete_ticket", "capability" => "write"}
    version = upload

    status = pipeline(version, manifest:, reflector: fake_worker(reflection).reflector).call

    assert_equal "rejected", status
    assert version.findings.exists?(stage: "s5", category: "undeclared_tool", severity: "high")
    assert_equal "fail", version.reload.step_state("reflect")
    assert_equal "todo", version.step_state("compare")
    assert_equal "Undeclared tool: delete_ticket", I18n.with_locale(:en) { version.findings.find_by!(category: "undeclared_tool").headline }
  end

  test "a write tool its agent's permissions never offer is rejected at reflect" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    reflection = FakeWorker.reflection_for(manifest)
    reflection["agents"][0].merge!("class" => "NotesDesk", "permissions" => "read_only", "dropped" => %w[write fetch])
    version = upload

    status = pipeline(version, manifest:, reflector: fake_worker(reflection).reflector).call

    assert_equal "rejected", status
    tools = version.findings.where(category: "unofferable_tool")
    assert_equal({"reply_to_ticket" => "high", "update_ticket_status" => "high", "fetch docs.rutanorte.mx" => "medium", "fetch status.linear.app" => "medium"},
      tools.to_h { [it.data["tool"], it.severity] })
    reply = tools.find { it.data["tool"] == "reply_to_ticket" }
    host = tools.find { it.data["host"] == "docs.rutanorte.mx" }
    assert_equal "nexo.yml capabilities.write", reply.where
    I18n.with_locale(:en) do
      assert_equal "Never offered to the model: reply_to_ticket", reply.headline
      assert_equal "The permissions of NotesDesk never allow it, so Nexo leaves it out of what the model sees. Declare permissions :approve so a person decides each call, or :auto to let it run.", reply.detail
      assert_match "never allow fetch", host.detail
    end
    I18n.with_locale(:es) do
      assert_equal "Nunca se ofrece al modelo: reply_to_ticket", reply.headline
      assert_match "Declara permissions :approve", reply.detail
      assert_match "nunca permiten fetch", host.detail
    end
  end

  test "a reflected memory tool with another capability, or without capabilities.memory, is rejected" do
    capabilities = FakeCell.manifest["capabilities"]
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0", capabilities: capabilities.merge("memory" => true, "write" => capabilities["write"] + ["remember"]))
    reflection = FakeWorker.reflection_for(manifest)
    reflection["agents"][0]["tools"].find { it["name"] == "remember" }.merge!("capability" => "ungated", "builtin" => true)
    version = upload

    assert_equal "rejected", pipeline(version, manifest:, reflector: fake_worker(reflection).reflector).call
    miscast = version.findings.find_by!(category: "builtin_tool_capability")
    assert_equal ["s5", "high", "remember", "write"], [miscast.stage, miscast.severity, *miscast.data.values_at("tool", "reason")]
    assert_empty version.findings.where(category: "undeclared_memory")
    assert_empty version.findings.where(category: "reserved_tool_name"), "Colmena's own class"
    I18n.with_locale(:en) do
      assert_equal "Memory tool with the wrong permission: remember", miscast.headline
      assert_match "Declare it with capability: :write", miscast.detail
    end
    I18n.with_locale(:es) { assert_match "Declárala con capability: :write", miscast.detail }

    undeclared = FakeCell.manifest(name: "release-notes", version: "1.0.1", capabilities: capabilities.merge("read" => capabilities["read"] + ["recall"]))
    renamed = upload
    reflected = FakeWorker.reflection_for(undeclared)
    reflected["agents"][0]["tools"].find { it["name"] == "recall" }["builtin"] = true
    assert_equal "rejected", pipeline(renamed, manifest: undeclared, reflector: fake_worker(reflected).reflector).call
    finding = renamed.findings.find_by!(category: "undeclared_memory")
    assert_equal ["s5", "high", "recall"], [finding.stage, finding.severity, finding.data["tool"]]
    assert_empty renamed.findings.where(category: "builtin_tool_capability"), "recall under read is its own capability"
    I18n.with_locale(:en) { assert_equal "recall uses the agent's memory, but capabilities.memory isn't true in nexo.yml.", finding.detail }
  end

  test "a package tool that takes a memory tool's name is rejected at reflect" do
    capabilities = FakeCell.manifest["capabilities"]
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0", capabilities: capabilities.merge("memory" => true, "write" => capabilities["write"] + ["remember"]))
    version = upload

    assert_equal "rejected", pipeline(version, manifest:, reflector: fake_worker(FakeWorker.reflection_for(manifest)).reflector).call
    reserved = version.findings.find_by!(category: "reserved_tool_name")
    assert_equal ["s5", "high", "remember"], [reserved.stage, reserved.severity, reserved.data["tool"]]
    assert_empty version.findings.where(category: "builtin_tool_capability"), "the capability is right; the class isn't Colmena's"
    I18n.with_locale(:en) do
      assert_equal "Reserved tool name: remember", reserved.headline
      assert_match "Rename this tool", reserved.detail
    end
  end

  test "a tool one agent drops and another offers is no finding" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    reflection = FakeWorker.reflection_for(manifest)
    writer = reflection["agents"][0].merge("class" => "Writer", "permissions" => "approve", "dropped" => [])
    reader = writer.merge("class" => "Reader", "permissions" => "read_only", "dropped" => %w[write fetch])
    reflection["agents"] = [reader, writer]
    version = upload

    assert_equal "ready", pipeline(version, manifest:, reflector: fake_worker(reflection).reflector).call
    assert_empty version.findings.where(category: "unofferable_tool")
  end

  test "a worker that can't load the package shows its own error" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    version = upload
    worker = fake_worker({"type" => "error", "message" => "ArgumentError: unknown keyword: :desc"})

    assert_equal "rejected", pipeline(version, manifest:, reflector: worker.reflector).call

    finding = version.findings.find_by!(category: "reflect_failed")
    assert_equal "The agent's worker answered: ArgumentError: unknown keyword: :desc", I18n.with_locale(:en) { finding.detail }
    assert_equal "El proceso del agente respondió: ArgumentError: unknown keyword: :desc", I18n.with_locale(:es) { finding.detail }

    other = upload
    runtime_error = fake_worker({"type" => "error", "message" => "LoadError: cannot load such file -- #{other.runtime_path}/app/tools/x.rb"})
    pipeline(other, manifest:, reflector: runtime_error.reflector).call
    assert_equal "LoadError: cannot load such file -- <runtime>/app/tools/x.rb", other.findings.find_by!(category: "reflect_failed").data["detail"]
  end

  test "a container or remote sandbox in the code is rejected at reflect" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    reflection = FakeWorker.reflection_for(manifest)
    reflection["agents"][0]["sandbox"] = {"type" => "docker", "image" => "node:22-slim"}
    reflection["workflows"] = [{"class" => "Nightly", "sandbox" => "Nexo::Sandboxes::Remote"}, {"class" => "Local", "sandbox" => "local"}, {"class" => "Prebuilt", "sandbox" => "Nexo::Sandboxes::Local"}]
    version = upload

    status = pipeline(version, manifest:, reflector: fake_worker(reflection).reflector).call

    assert_equal "rejected", status
    assert_equal [%w[docker high], %w[remote high]], version.findings.where(stage: "s5", category: "unsupported_sandbox").order(:id).map { [it.data["name"], it.severity] }
    assert_equal ["unsupported_sandbox"], version.findings.where(stage: "s5").distinct.pluck(:category), "a Local, prebuilt or not, is accepted"
    assert_equal "fail", version.reload.step_state("reflect")
    assert_equal "Asks for a sandbox this server can't run: docker", I18n.with_locale(:en) { version.findings.find_by!(category: "unsupported_sandbox").headline }
  end

  test "ruby mismatch is rejected" do
    lockfile = {"stage" => "s1", "category" => "lockfile", "severity" => "high", "path" => "Gemfile.lock",
                "line" => 3, "message" => "Gemfile.lock was resolved with Ruby 3.3.6; Colmena runs >= 4.0, < 4.2", "data" => {}}
    version = upload

    status = pipeline(version, manifest: FakeCell.manifest(version: "1.6.0"), findings: [lockfile]).call

    assert_equal "rejected", status
    version.reload
    assert_equal %w[ok fail todo todo todo todo], version.step_states.values_at(*PackageVersion::STEPS)
    assert version.findings.exists?(stage: "s1", category: "lockfile", severity: "high", line: 3)
    assert_equal packages(:support_triage), version.package, "identified, so it shows under the agent"
  end

  test "steps and the verdict are broadcast" do
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.0")
    version = upload
    broadcaster = Colmena::Broadcaster.new
    events = broadcaster.subscribe("package_version:#{version.id}")
    agents = broadcaster.subscribe("agents")

    status = Intake::Pipeline.new(version, cell: fake_cell(manifest).cell, installer: Installer.new([]),
      reflector: fake_worker(FakeWorker.reflection_for(manifest)).reflector, broadcaster:).call

    assert_equal "ready", status
    messages = Array.new(events.size) { events.pop }
    assert_equal({step: "unpack", state: "run"}, messages.first)
    assert_equal({verdict: "ready"}, messages.last)
    assert_equal [{refresh: true}], [agents.pop]
  end

  test "a blocking install finding stops before reflect" do
    unsupported = {"stage" => "s4", "category" => "unsupported_nexo", "severity" => "high", "path" => "Gemfile.lock", "message" => "nexo_ai 0.12.0"}
    version = upload

    status = pipeline(version, manifest: FakeCell.manifest(version: "1.6.0"), installer: Installer.new([unsupported])).call

    assert_equal "rejected", status
    assert_equal %w[fail todo todo], version.reload.step_states.values_at("install", "reflect", "compare")
  end

  test "a worker that can't reflect rejects the version" do
    version = upload
    reflector = Struct.new(:error).new(nil)
    def reflector.call(_version) = raise(Intake::Reflector::Error, "no answer")

    status = pipeline(version, manifest: FakeCell.manifest(version: "1.6.0"), reflector:).call

    assert_equal "rejected", status
    assert version.findings.exists?(stage: "s5", category: "reflect_failed", severity: "high")
    assert_equal "fail", version.reload.step_state("reflect")
  end

  test "a host that can't run the worker sandbox rejects at reflect, and a re-upload re-checks it" do
    version = upload
    reflector = Struct.new(:error).new(nil)
    def reflector.call(_version) = raise(Intake::WorkerReflector::Unavailable)

    pipeline(version, manifest: FakeCell.manifest(version: "1.6.0"), reflector:).call

    assert version.findings.exists?(stage: "s0", category: "sandbox_unavailable")
    assert version.reload.recheck!(by: users(:maintainer))
  end

  test "same version different digest is rejected" do
    version = upload

    status = pipeline(version, manifest: FakeCell.manifest).call

    assert_equal "rejected", status
    version.reload
    assert_nil version.package
    assert_nil version.version
    conflict = version.findings.find_by!(category: "version_conflict")
    assert_equal %w[s0 high], [conflict.stage, conflict.severity]
    assert_equal "1.5.0 ya existe con otro contenido", I18n.with_locale(:es) { conflict.headline }
    assert_equal %w[ok fail todo], version.step_states.values_at("unpack", "manifest", "code")
  end

  test "a rejected version gives up its number to the fixed package" do
    shell = {"stage" => "s3", "category" => "Nexo/NoShell", "severity" => "high", "path" => "tools/export.rb", "line" => 2, "message" => "system runs a process", "data" => {}}
    rejected = upload
    pipeline(rejected, manifest: FakeCell.manifest(version: "1.6.0", description: "Broken release."), findings: [shell]).call

    assert_equal ["rejected", "1.6.0"], [rejected.reload.status, rejected.version]
    assert_equal "Triages new Linear issues and drafts customer replies.", packages(:support_triage).reload.description, "a rejected version doesn't describe the package"

    fixed = upload
    status = pipeline(fixed, manifest: FakeCell.manifest(version: "1.6.0", description: "Fixed release.")).call

    assert_equal "needs_review", status
    assert_equal [packages(:support_triage), "1.6.0"], [fixed.reload.package, fixed.version]
    assert_equal [nil, nil, "rejected"], [rejected.reload.package, rejected.version, rejected.status]
    assert_equal "Fixed release.", packages(:support_triage).reload.description
  end

  test "a declined version that never ran gives up its number; one that ran keeps it" do
    declined = upload
    pipeline(declined, manifest: FakeCell.manifest(version: "1.6.0")).call
    declined.reload.update_columns(declined_at: Time.current, declined_by_id: users(:owner).id)

    fixed = upload
    assert_equal "needs_review", pipeline(fixed, manifest: FakeCell.manifest(version: "1.6.0", description: "Fixed release.")).call
    assert_equal [packages(:support_triage), "1.6.0"], [fixed.reload.package, fixed.version]
    assert_equal [nil, nil], [declined.reload.package, declined.version]

    fixed.update_columns(declined_at: Time.current, declined_by_id: users(:owner).id, activated_at: 1.day.ago)
    again = upload
    assert_equal "rejected", pipeline(again, manifest: FakeCell.manifest(version: "1.6.0")).call
    assert again.findings.exists?(category: "version_conflict")
    assert_equal "1.6.0", fixed.reload.version
  end

  test "new capabilities since the active version are findings" do
    version = upload

    pipeline(version, manifest: FakeCell.manifest(version: "1.6.0")).call

    found = version.findings.where(stage: "s6").pluck(:category, :severity, :data).map { |category, severity, data| [category, severity, data["tool"] || data["host"]] }
    assert_includes found, ["new_capability", "medium", "update_ticket_status"]
    assert_includes found, ["new_host", "info", "status.linear.app"]
    assert_equal "needs_review", version.reload.status
  end

  test "a version that needs what the active one needs comes out bound; one that needs more doesn't" do
    version = upload
    pipeline(version, manifest: FakeCell.manifest(version: "1.6.0")).call
    assert version.reload.bindings_complete?
    assert_equal package_bindings(:triage_140_model), version.bindings.find_by!(kind: "provider").copied_from

    other = upload
    pipeline(other, manifest: FakeCell.manifest(version: "1.7.0", secrets: %w[HELPDESK_TOKEN SLACK_TOKEN])).call
    assert_equal "needs_review", other.reload.status
    assert_empty other.bindings
  end

  test "a cell that hangs is stopped and the version rejected" do
    version = upload
    require_sandbox!
    cell = FakeCell.new(manifest: nil, sleep_for: 10).cell(timeout: 0.5)

    status = Intake::Pipeline.new(version, cell:, broadcaster: Colmena::Broadcaster.new).call

    assert_equal "rejected", status
    assert version.findings.exists?(stage: "s0", category: "cell_timeout", severity: "high")
    assert_equal "fail", version.reload.step_state("unpack")
  end

  test "a host that can't run the sandbox rejects without running the cell" do
    version = upload

    status = Intake::Pipeline.new(version, cell: Intake::Cell.new(sandbox: UnavailableSandbox), broadcaster: Colmena::Broadcaster.new).call

    assert_equal "rejected", status
    assert_equal [["s0", "sandbox_unavailable", "high"]], version.findings.pluck(:stage, :category, :severity)
    assert_equal "fail", version.reload.step_state("unpack")
  end

  test "a failing collaborator rejects with an internal error and runs again cleanly" do
    version = upload
    broken = Installer.new([])
    def broken.call(_version) = raise(IOError, "secret detail")
    log = StringIO.new

    status = Intake::Pipeline.new(version, cell: fake_cell(FakeCell.manifest(version: "1.6.0")).cell, installer: broken,
      broadcaster: Colmena::Broadcaster.new, log: Colmena::Log.new(log)).call

    assert_equal "rejected", status
    assert_equal "fail", version.reload.step_state("install")
    assert version.findings.exists?(stage: "s0", category: "internal_error", severity: "high")
    assert_includes log.string, "error_class=IOError"
    refute_includes log.string, "secret detail"

    assert_equal "needs_review", pipeline(version, manifest: FakeCell.manifest(version: "1.6.0")).call
    refute version.findings.exists?(category: "internal_error")
  end

  private

  def upload = PackageVersion.receive!(io: StringIO.new("\x28\xB5\x2F\xFD#{SecureRandom.hex(16)}".b), by: users(:maintainer))

  def fake_cell(manifest, findings: [])
    require_sandbox!
    FakeCell.new(manifest:, findings:)
  end

  def fake_worker(reflection) = FakeWorker.new(reflection).tap { @closing << it }

  # The cell, installer and reflector at their seams: a reflection that matches the manifest.
  def pipeline(version, manifest:, findings: [], installer: Installer.new([]), reflector: nil)
    reflector ||= fake_worker(FakeWorker.reflection_for(manifest || {})).reflector
    Intake::Pipeline.new(version, cell: fake_cell(manifest, findings:).cell, installer:, reflector:, broadcaster: Colmena::Broadcaster.new)
  end
end
