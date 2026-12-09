# frozen_string_literal: true

require "test_helper"

# The opt-in LLM review step (Intake::Pipeline#review, Intake::LlmReviewer). The review worker is
# a FakeWorker behind a fake Workers::Launch: the process boundary is the only thing faked.
class ReviewTest < ColmenaTest
  # Workers::Launch's seam: `worker` hands back the FakeWorker's socket at the asked path.
  class FakeLaunch
    Process = Struct.new(:killed) do
      def kill = self.killed = true

      def wait = nil
    end

    class << self
      attr_accessor :worker, :started
    end

    def initialize(_runtime, socket_dir:)
      @socket_dir = socket_dir
    end

    def egress_path = Pathname(@socket_dir).join("egress.sock")

    def worker(socket, review:)
      self.class.started << review
      File.symlink(self.class.worker.socket_path, socket)
      [Process.new(false), nil]
    end
  end

  # The installer's seam: the runtime directory, already bundled.
  Installer = Struct.new(:installed) do
    def prepare(runtime) = FileUtils.mkdir_p(runtime.join("app")) && runtime

    def bundle(runtime) = (installed << runtime) && []
  end

  # The install step's seam (Intake::Installer#call): installed, no findings.
  Installed = Struct.new(:findings) { def call(_version) = [] }

  def setup
    @closing = []
    FakeLaunch.started = []
  end

  def teardown = @closing.each(&:close)

  test "disabled by default" do
    version = upload

    status = pipeline(version).call

    assert_equal "ready", status
    refute version.reload.step_states.key?("review"), "no review step while the setting is off"
    assert_equal PackageVersion::STEPS, version.steps
    assert_empty version.findings.where(stage: "s7")
    assert_empty FakeLaunch.started, "no review worker started"
  end

  test "findings never clear blocking" do
    turn_on!
    ready = upload
    reviewing(findings: [{"category" => "suspicious", "severity" => "high", "path" => "tools/post_note.rb", "line" => 3, "message" => "Envía el entorno a un sitio externo."},
      {"category" => "intent_mismatch", "severity" => "low", "path" => "secrets.rb", "line" => nil, "message" => "Not in the package."}])

    assert_equal "needs_review", pipeline(ready).call, "a review warning moves ready to needs_review"
    finding = ready.findings.find_by!(stage: "s7")
    assert_equal ["suspicious", "medium", {"source" => "llm"}, "tools/post_note.rb:3"], [finding.category, finding.severity, finding.data, finding.where]
    assert_equal 1, ready.findings.where(stage: "s7").count, "a path outside the file list is dropped"
    assert_equal "ok", ready.reload.step_state("review")
    assert_predicate ready, :needs_second_person?
    assert_equal [true], FakeLaunch.started
    usage = UsageRecord.find_by!(package_version_id: ready.id)
    assert_nil usage.run_id
    assert_equal [900, 80, 420], [usage.input_tokens, usage.output_tokens, usage.cost_micros]

    rejected = upload
    manifest = FakeCell.manifest(name: "release-notes", version: "1.0.1")
    reflection = FakeWorker.reflection_for(manifest)
    reflection["agents"][0]["tools"] << {"name" => "delete_ticket", "capability" => "write"}
    assert_equal "rejected", pipeline(rejected, manifest:, reflection:).call
    refute rejected.reload.step_states.key?("review"), "a rejected version isn't reviewed"
    assert_equal [true], FakeLaunch.started
  end

  test "a review that can't run fails its step with a note and leaves the verdict" do
    turn_on!
    version = upload
    log = StringIO.new
    reviewing(error: "review_failed: RubyLLM::ServerError")

    assert_equal "ready", pipeline(version, log: Colmena::Log.new(log)).call
    assert_equal "fail", version.reload.step_state("review")
    note = version.findings.find_by!(stage: "s7")
    assert_equal %w[review_unavailable info], [note.category, note.severity]
    assert_equal ["No se pudo hacer la revisión con LLM", "El veredicto sale solo de las demás revisiones. Revisa el proveedor de la revisión en Equipo, Instancia."],
      I18n.with_locale(:es) { [note.headline, note.detail] }
    assert_match(/event=intake.review_failed package_version_id=#{version.id} error_class=Intake::LlmReviewer::Error/, log.string)
    refute_match(/RubyLLM|ServerError/, log.string)
  end

  test "a provider that lost its default model gets a note saying why, and no worker starts" do
    turn_on!
    provider_configs(:openai).update_column(:default_model, nil)
    version = upload
    log = StringIO.new

    assert_equal "ready", pipeline(version, log: Colmena::Log.new(log)).call
    assert_equal "fail", version.reload.step_state("review")
    assert_empty FakeLaunch.started, "no review worker started"
    note = version.findings.find_by!(stage: "s7")
    assert_equal ["review_unavailable", {"reason" => "no_default_model"}], [note.category, note.data]
    assert_equal "The review's provider has no default model. Set one in Connections, or pick another provider in Team, Instance.",
      I18n.with_locale(:en) { note.detail }
    assert_nil note.where, "a note about the whole package names no file"
    assert_match(/event=intake.review_failed package_version_id=#{version.id} error_class=Intake::LlmReviewer::NoModel/, log.string)
  end

  test "the request holds the intent, the file list and the tool sources within the caps" do
    version = upload
    app = version.runtime_path.join("app")
    write_package(app)
    File.write(app.join("tools/big.rb"), "# post_note\n#{"x" * 70_000}")
    File.write(app.join("notes.md"), "post_note")
    version.update!(manifest: {"name" => "uptime-notes", "entry" => "agent.rb", "intent" => "Summarizes uptime checks."},
      reflection: {"agents" => [{"tools" => [{"name" => "post_note", "capability" => "write"}]}]})

    request = Intake::LlmReviewer.request(version, locale: "en")

    assert_equal "Summarizes uptime checks.", request["intent"]
    assert_equal %w[agent.rb nexo.yml notes.md tools/big.rb tools/post_note.rb], request["files"]
    assert_equal %w[agent.rb tools/big.rb tools/post_note.rb], request["sources"].map { it["path"] }
    assert_equal 64 * 1024, request["sources"][1]["content"].bytesize
    assert request["truncated"]
    assert_equal "en", request["locale"]
  end

  test "sources past the total cap are left out, never sent as anything but files" do
    app = Pathname(Dir.mktmpdir)
    paths = (1..5).map { "tools/t#{it}.rb" }
    FileUtils.mkdir_p(app.join("tools"))
    paths.each { File.write(app.join(it), "x" * 70_000) }

    sources, truncated = Intake::LlmReviewer.sources(app, paths)

    assert truncated
    assert sources.all?(Hash)
    assert_equal paths.first(4), sources.map { it["path"] }
    assert_equal 256 * 1024, sources.sum { it["content"].bytesize }
  ensure
    FileUtils.rm_rf(app) if app
  end

  test "a new read tool says webhook runs use it without asking; a new write tool says they ask" do
    finding = ->(capability, tool) { Finding.new(category: "new_capability", severity: "medium", stage: "s6", message: "x", data: Intake::Review.data_for(:added_capabilities, [capability, tool]).merge("from" => "1.4.0")) }

    read, write = finding.call("read", "recall"), finding.call("write", "remember")
    assert_equal "read", read.data["reason"]
    refute write.data.key?("reason")
    I18n.with_locale(:en) do
      assert_equal ["New read permission: recall", "Not in 1.4.0. It's declared as a read, so webhook runs use it without asking a person."], [read.headline, read.detail]
      assert_equal "Not in 1.4.0. Webhook runs will ask a person before using it.", write.detail
    end
    I18n.with_locale(:es) { assert_includes read.detail, "sin preguntar" }
  end

  test "an added memory capability is a medium new_capability finding, none when both declare it" do
    active = package_versions(:triage_140)
    version = package_versions(:triage_150)
    with_memory = ->(v) { v.update_column(:manifest, v.manifest.merge("capabilities" => v.manifest["capabilities"].merge("memory" => true))) }
    with_memory.call(version)

    memory = Intake::Review.changes(version, active).select { it["data"]["capability"] == "memory" }
    assert_equal [["s6", "new_capability", "medium", "nexo.yml"]], memory.map { it.values_at("stage", "category", "severity", "path") }
    assert_equal({"capability" => "memory", "reason" => "memory", "key" => "capabilities.memory", "from" => "1.4.0"}, memory.sole["data"])
    assert version.diff_against(active).additions?
    I18n.with_locale(:en) { assert_includes version.diff_against(active).sentence, "memory between runs" }
    I18n.with_locale(:es) { assert_includes version.diff_against(active).sentence, "memoria entre ejecuciones" }

    with_memory.call(active)
    assert_empty Intake::Review.changes(version, active).select { it["data"]["capability"] == "memory" }
  end

  test "an added outputs capability is a medium new_capability finding that needs a second person" do
    active = package_versions(:triage_140)
    version = package_versions(:triage_150)
    with_outputs = ->(v) { v.update_column(:manifest, v.manifest.merge("capabilities" => v.manifest["capabilities"].merge("outputs" => true))) }
    with_outputs.call(version)

    outputs = Intake::Review.changes(version, active).select { it["data"]["capability"] == "outputs" }
    assert_equal [["s6", "new_capability", "medium", "nexo.yml"]], outputs.map { it.values_at("stage", "category", "severity", "path") }
    assert_equal({"capability" => "outputs", "reason" => "outputs", "key" => "capabilities.outputs", "from" => "1.4.0"}, outputs.sole["data"])
    assert_equal [true], version.diff_against(active).added_outputs
    assert version.diff_against(active).additions?
    I18n.with_locale(:en) { assert_includes version.diff_against(active).sentence, "saving files" }
    I18n.with_locale(:es) { assert_includes version.diff_against(active).sentence, "guardar archivos" }
    finding = Finding.new(category: "new_capability", severity: "medium", stage: "s6", message: "x", data: outputs.sole["data"])
    I18n.with_locale(:en) { assert_equal ["New permission: saving files", true], [finding.headline, finding.detail.include?("1.4.0")] }
    I18n.with_locale(:es) { assert_equal "Nuevo permiso: guardar archivos", finding.headline }

    with_outputs.call(active)
    assert_empty Intake::Review.changes(version, active).select { it["data"]["capability"] == "outputs" }
  end

  test "an unknown personal data kind in the input schema is a note on the schema file" do
    version = package_versions(:triage_150)
    assert_empty Intake::Review.personal_data(version), "no schema"

    version.manifest = version.manifest.merge("inputs" => {"schema" => "schemas/input.json"})
    FileUtils.mkdir_p(version.runtime_path.join("app/schemas"))
    File.write(version.runtime_path.join("app/schemas/input.json"), JSON.generate({"type" => "object", "properties" => {
      "name" => {"type" => "string", "x-colmena-pii" => "NAME"}, "dob" => {"type" => "string", "x-colmena-pii" => "BIRTHDAY"}
    }}))

    note = Intake::Review.personal_data(version).sole
    assert_equal ["s6", "unknown_pii_kind", "info", "schemas/input.json"], note.values_at("stage", "category", "severity", "path")
    assert_equal({"name" => "dob", "detail" => "BIRTHDAY", "key" => "dob"}, note["data"])
    finding = Finding.new(note.slice("stage", "category", "severity", "path", "message", "data"))
    I18n.with_locale(:en) { assert_equal "dob is marked as personal data of an unknown kind, BIRTHDAY: it isn't redacted", finding.headline }
    I18n.with_locale(:es) { assert_equal "dob está marcado como dato personal de un tipo desconocido, BIRTHDAY: no se oculta", finding.headline }
    assert_equal "ready", Intake::Review.verdict([finding]), "a note only"
  end

  test "many unknown personal data kinds are one note naming the first 20 fields and the total" do
    version = package_versions(:triage_150)
    version.manifest = version.manifest.merge("inputs" => {"schema" => "schemas/input.json"})
    FileUtils.mkdir_p(version.runtime_path.join("app/schemas"))
    properties = (1..25).to_h { ["f#{it}", {"type" => "string", "x-colmena-pii" => (it.odd? ? "BIRTHDAY" : "PET")}] }
    File.write(version.runtime_path.join("app/schemas/input.json"), JSON.generate({"type" => "object", "properties" => properties}))

    note = Intake::Review.personal_data(version).sole
    assert_equal ["s6", "unknown_pii_kind", "info", "schemas/input.json"], note.values_at("stage", "category", "severity", "path")
    assert_equal({"reason" => "many", "total" => 25, "name" => "#{(1..20).map { "f#{it}" }.join(", ")}, …", "detail" => "BIRTHDAY, PET"}, note["data"])
    finding = Finding.new(note.slice("stage", "category", "severity", "path", "message", "data"))
    I18n.with_locale(:en) do
      assert_equal "25 fields are marked as personal data of unknown kinds (BIRTHDAY, PET): they aren't redacted", finding.headline
      assert_equal "Fields: #{note["data"]["name"]}", finding.detail
    end
    I18n.with_locale(:es) do
      assert_equal "25 campos están marcados como datos personales de tipos desconocidos (BIRTHDAY, PET): no se ocultan", finding.headline
      assert_equal "Campos: #{note["data"]["name"]}", finding.detail
    end
  end

  private

  def turn_on!
    provider_configs(:openai).update_column(:default_model, "gpt-4.1-mini")
    Setting.current.update!(llm_review_provider_config: provider_configs(:openai))
  end

  def reviewing(**script)
    FakeLaunch.worker = FakeWorker.new(script: FakeWorker.reviews(**script)).tap { @closing << it }
  end

  def upload = PackageVersion.receive!(io: StringIO.new("\x28\xB5\x2F\xFD#{SecureRandom.hex(16)}".b), by: users(:maintainer))

  def write_package(app)
    FileUtils.mkdir_p(app.join("tools"))
    File.write(app.join("nexo.yml"), "name: uptime-notes\n")
    File.write(app.join("agent.rb"), "class Notes < Nexo::Agent; tools PostNote, capability: :write; end\n")
    File.write(app.join("tools/post_note.rb"), "class PostNote < Colmena::Tool\nend\n")
  end

  def pipeline(version, manifest: FakeCell.manifest(name: "release-notes", version: "1.0.0"), reflection: nil, log: Colmena::Log.new(StringIO.new))
    require_sandbox!
    write_package(version.runtime_path.join("app"))
    reflector = FakeWorker.new(reflection || FakeWorker.reflection_for(manifest)).tap { @closing << it }.reflector
    runtimes = Dir.mktmpdir("review-runtimes").tap { |dir| @closing << Struct.new(:dir) { def close = FileUtils.rm_rf(dir) }.new(dir) }
    llm_reviewer = Intake::LlmReviewer.new(launch: FakeLaunch, installer: Installer.new([]), runtimes:)
    Intake::Pipeline.new(version, cell: FakeCell.new(manifest:).cell, installer: Installed.new([]), reflector:, llm_reviewer:,
      broadcaster: Colmena::Broadcaster.new, log:)
  end
end
