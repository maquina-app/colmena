# frozen_string_literal: true

require "test_helper"

class ApiPackagesTest < RouteTest
  NEXO = "\x28\xB5\x2F\xFD".b + "a package's bytes".b

  test "push with token creates version" do
    post "/api/packages", {"package" => upload(NEXO)}, bearer(CI_PUSH_TOKEN)

    assert_equal 201, last_response.status
    version = PackageVersion.order(:id).last
    assert_equal({"url" => "http://example.org/package_versions/#{version.id}", "id" => version.id, "status" => "uploaded"}, JSON.parse(last_response.body))
    assert_equal users(:maintainer), version.uploaded_by
    assert_equal NEXO, File.binread(version.path)

    assert_no_difference -> { PackageVersion.count } do
      post "/api/packages", {"package" => upload(NEXO)}, bearer(CI_PUSH_TOKEN)
    end
    assert_equal 201, last_response.status
    assert_equal version.id, JSON.parse(last_response.body)["id"]
  end

  test "the token's user uploaded the version, so they can't approve it" do
    post "/api/packages", {"package" => upload(NEXO)}, bearer(CI_PUSH_TOKEN)
    version = PackageVersion.order(:id).last
    version.update!(package: packages(:support_triage), version: "1.6.0", status: "needs_review")

    refute version.acknowledge!(by: users(:maintainer))
    assert_equal :own_upload, version.acknowledgement_refusal
  end

  test "past the hourly intakes, or rechecking the same bytes minutes later, answers 429" do
    post "/api/packages", {"package" => upload(NEXO)}, bearer(CI_PUSH_TOKEN)
    version = PackageVersion.order(:id).last
    version.update!(status: "rejected")
    version.findings.create!(stage: "s0", category: "cell_timeout", severity: "high", path: ".", message: "The cell ran for more than 120 seconds")
    AuditEvent.record!(actor: users(:maintainer), action: "package.rechecked", subject: version)

    post "/api/packages", {"package" => upload(NEXO)}, bearer(CI_PUSH_TOKEN)
    assert_equal 429, last_response.status
    assert_includes JSON.parse(last_response.body)["error"], "10 minutos"
    assert version.reload.rejected?

    (PackageVersion::INTAKES_PER_HOUR - 2).times { AuditEvent.record!(actor: users(:maintainer), action: "package.uploaded", subject: nil) }
    post "/api/packages", {"package" => upload(NEXO + "x")}, bearer(CI_PUSH_TOKEN)
    assert_equal 429, last_response.status
    assert_includes JSON.parse(last_response.body)["error"], "20 paquetes"
  end

  test "viewer token is forbidden" do
    token = ApiToken.issue(user: users(:viewer), name: "laptop").token
    post "/api/packages", {"package" => upload(NEXO)}, bearer(token)

    assert_equal 403, last_response.status
    assert_equal({"error" => "forbidden"}, JSON.parse(last_response.body))
    post "/api/packages", {"package" => upload(NEXO)}
    assert_equal 401, last_response.status
  end

  test "an empty file or wrong magic is 422 with the reason" do
    post "/api/packages", {"package" => upload("")}, bearer(CI_PUSH_TOKEN)
    assert_equal 422, last_response.status
    assert_equal({"error" => "El archivo está vacío.", "findings" => []}, JSON.parse(last_response.body))

    post "/api/packages", {"package" => upload("PK\x03\x04")}, bearer(CI_PUSH_TOKEN)
    assert_equal 422, last_response.status
    assert_match(/nexo-pack pack/, JSON.parse(last_response.body)["error"])
  end

  test "too large is 413" do
    post "/api/packages", {}, bearer(CI_PUSH_TOKEN).merge("CONTENT_LENGTH" => (Colmena::UploadLimit::MAX_BYTES + 1).to_s)

    assert_equal 413, last_response.status
  end

  private

  def bearer(token) = {"HTTP_AUTHORIZATION" => "Bearer #{token}"}

  def upload(bytes)
    file = Tempfile.new(["push", ".nexo"]).tap { it.binmode }
    file.write(bytes)
    file.rewind
    Rack::Test::UploadedFile.new(file.path, "application/octet-stream", true)
  end
end
