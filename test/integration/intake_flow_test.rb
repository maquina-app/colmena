# frozen_string_literal: true

require "test_helper"

class IntakeFlowTest < RouteTest
  Installer = Struct.new(:result) do
    def call(_version) = result
  end

  def setup
    require_sandbox!
    fixture = package_versions(:triage_150)
    fixture.findings.delete_all
    fixture.delete
    @cell = FakeCell.new(manifest: FakeCell.manifest)
    @worker = FakeWorker.new(FakeWorker.reflection_for(FakeCell.manifest))
  end

  def teardown
    @worker.close
  end

  test "upload review activate rollback" do
    sign_in_as users(:maintainer)
    bytes = "\x28\xB5\x2F\xFD".b + SecureRandom.random_bytes(64)
    post "/packages", {"package" => Rack::Test::UploadedFile.new(StringIO.new(bytes), "application/octet-stream", true, original_filename: "support-triage-1.5.0.nexo")}, SAME_ORIGIN
    version = PackageVersion.order(:id).last
    assert_equal "/package_versions/#{version.id}", URI(last_response.location).path
    assert_equal "uploaded", version.status

    # What Runtime::IntakeRunner does for each uploaded version.
    assert_equal 1, PackageVersion.where(id: version.id, status: "uploaded").update_all(status: "checking")
    Intake::Pipeline.new(version, cell: @cell.cell, installer: Installer.new([]), reflector: @worker.reflector).call
    version.reload
    assert_equal "needs_review", version.status
    assert_equal "1.5.0", version.version
    assert version.findings.exists?(category: "new_capability", severity: "medium")
    assert version.bindings_complete?, "it needs what 1.4.0 needs, so it takes 1.4.0's connections"

    get "/package_versions/#{version.id}"
    assert_includes last_response.body, "Ver hallazgos"
    get "/agents/support-triage/findings"
    assert_includes last_response.body, "Nuevo permiso de escritura: update_ticket_status"

    # The uploader can't approve it or pick the provider; the owner does both.
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    assert_nil version.reload.acknowledgement
    sign_in_as users(:owner)
    post "/agents/support-triage/acknowledgements", {"version" => "1.5.0", "reviewed" => "1"}, SAME_ORIGIN
    patch "/agents/support-triage/bindings", {"version" => "1.5.0", "provider_config_id" => provider_configs(:openai).id.to_s, "model" => "gpt-5",
      "mcp" => {"linear" => mcp_servers(:github).id.to_s}, "secrets" => {"HELPDESK_TOKEN" => secrets(:slack_bot).id.to_s}}, SAME_ORIGIN
    sign_in_as users(:maintainer)
    get "/agents/support-triage/versions"
    assert_includes last_response.body, %(commandfor="activate-#{version.id}-dialog")
    assert_includes last_response.body, "¿Activar 1.5.0?"

    put "/agents/support-triage/active_version", {"version" => "1.5.0"}, SAME_ORIGIN
    assert_equal version, packages(:support_triage).reload.active_version
    follow_redirect!
    assert_includes last_response.body, "1.5.0 es la versión activa."

    put "/agents/support-triage/active_version", {"version" => "1.4.0"}, SAME_ORIGIN
    assert_equal package_versions(:triage_140), packages(:support_triage).reload.active_version

    events = AuditEvent.where(action: %w[package.uploaded package.acknowledgement_refused package.warnings_acknowledged package.bindings_updated package.activated package.rolled_back]).order(:id)
    assert_equal %w[package.uploaded package.bindings_updated package.acknowledgement_refused package.warnings_acknowledged package.bindings_updated package.activated package.rolled_back], events.pluck(:action)
    assert_equal [{"version" => "1.5.0", "from" => "1.4.0"}, {"version" => "1.4.0", "from" => "1.5.0"}], events.last(2).map(&:data)
    assert_equal %i[maintainer maintainer maintainer owner owner maintainer maintainer].map { users(it) }, events.map(&:actor)
  end
end
