# frozen_string_literal: true

require "test_helper"

# The Outputs tab, GET /runs/:id/outputs/:name, the API's /api/runs and the ?wait reply's outputs.
class RunOutputsRouteTest < RouteTest
  HTML = "<script>alert(1)</script><h1>Refunds for Laura</h1>"

  def run_with_outputs(status = "done")
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(run.id)
    run = run.reload
    RunOutput.store!(run:, name: "report.html", content_type: "text/html", content: HTML)
    RunOutput.store!(run:, name: "chart.png", content_type: "image/png", content: "\x89PNG\xFF".b)
    RunOutput.store!(run:, name: "long.txt", content_type: "text/plain", content: "a" * 70_000)
    run.record_event!("output_saved", {"name" => "report.html", "byte_size" => 12_288, "replaced" => false})
    run.finish!(status, result: {"ok" => true}, error: (status == "failed") ? "boom" : nil) unless status == "running"
    run.reload
  end

  def bearer(token) = {"HTTP_AUTHORIZATION" => "Bearer #{token}"}

  def json = JSON.parse(last_response.body)

  test "the Outputs tab lists each file with type, size, download and an escaped preview, in es and en" do
    run = run_with_outputs
    owner = users(:owner)
    {"es" => ["Archivos", "Descargar", "Vista previa", "Se muestran los primeros 64 KB", "Guardó report.html (12.0 KB)"],
     "en" => ["Files", "Download", "Preview", "Showing the first 64 KB", "Saved report.html (12.0 KB)"]}.each do |locale, words|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs/#{run.id}/outputs"
      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<html lang="#{locale}")
      words.first(4).each { assert_includes last_response.body, it, locale }
      get "/runs/#{run.id}"
      assert_includes last_response.body, words.last, locale
    end

    get "/runs/#{run.id}/outputs"
    body = last_response.body
    assert_includes body, "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute_includes body, "<script>alert(1)"
    assert_includes body, "image/png"
    assert_includes body, "68.4 KB"
    # Counted, not searched for "PNG": the page's random CSRF token can contain those letters.
    assert_equal 2, body.scan(%(<details data-runs-part="preview">)).size, "the two text files have a preview, the binary one none"
    links = body.scan(%r{<a [^>]*href="/runs/#{run.id}/outputs/[^"]+"[^>]*>})
    assert_equal 6, links.size, "a name link and a Download button per file"
    assert links.all? { it.include?(" download") && it.include?(%(data-turbo="false")) }, links.join("\n")
    assert_includes body, %(aria-label="Download report.html")
    refute_includes body, "These files are kept", "a done run's files need no line"
  end

  test "a failed run's files are kept and say so; a running run's may grow; none is the empty state" do
    viewer = users(:viewer)
    failed = run_with_outputs("failed")
    running = run_with_outputs("running")
    empty = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: users(:owner))
    Run.claim(empty.id)
    empty.reload.finish!("done")
    {"es" => ["Guardados por una ejecución que terminó", "Falló", "La ejecución sigue en curso", "Sin archivos"],
     "en" => ["Saved by a run that ended", "Failed", "The run is still going", "No files"]}.each do |locale, (ended, status, going, none)|
      viewer.update_column(:locale, locale)
      sign_in_as viewer if locale == "es"
      get "/runs/#{failed.id}/outputs"
      assert_includes last_response.body, ended
      assert_includes last_response.body, %(data-variant="failed">#{status}</span>)
      get "/runs/#{running.id}/outputs"
      assert_includes last_response.body, going
      get "/runs/#{empty.id}/outputs"
      assert_includes last_response.body, none
    end
  end

  test "a viewer sees names, types and sizes, but no link, preview or download" do
    run = run_with_outputs
    viewer = users(:viewer)
    {"es" => "solo los abre quien puede ejecutar agentes", "en" => "only people who can run agents open them"}.each do |locale, note|
      viewer.update_column(:locale, locale)
      sign_in_as viewer if locale == "es"
      get "/runs/#{run.id}/outputs"
      assert_includes last_response.body, note
    end
    body = last_response.body
    assert_includes body, "report.html"
    assert_includes body, "image/png"
    refute_includes body, "/runs/#{run.id}/outputs/"
    refute_includes body, "<details"
    refute_includes body, "Refunds for Laura"

    get "/runs/#{run.id}/outputs/report.html"
    assert_equal 403, last_response.status
    assert_nil AuditEvent.find_by(action: "run.output_downloaded")
  end

  test "a download is an attachment with nosniff, never cached, audited by name; operator and up" do
    run = run_with_outputs
    sign_in_as users(:operator)

    get "/runs/#{run.id}/outputs/report.html"
    assert_equal 200, last_response.status
    assert_equal HTML, last_response.body
    assert_equal "text/html", last_response.headers["content-type"]
    assert_equal %(attachment; filename="report.html"), last_response.headers["content-disposition"]
    assert_equal "nosniff", last_response.headers["x-content-type-options"]
    assert_equal "no-store", last_response.headers["cache-control"]
    event = AuditEvent.find_by(action: "run.output_downloaded")
    assert_equal [users(:operator), run, {"name" => "report.html"}], [event.actor, event.subject, event.data]
    name = users(:operator).name
    I18n.with_locale(:en) { assert_equal "#{name} downloaded report.html from run_#{run.id}", event.sentence }
    I18n.with_locale(:es) { assert_equal "#{name} descargó report.html de run_#{run.id}", event.sentence }

    get "/runs/#{run.id}/outputs/chart.png"
    assert_equal "\x89PNG\xFF".b, last_response.body.b

    get "/runs/#{run.id}/outputs/missing.txt"
    assert_equal 404, last_response.status
    get "/runs/#{run.id}/outputs/.."
    assert_equal 404, last_response.status
    run.update_column(:content_purged_at, Time.current)
    get "/runs/#{run.id}/outputs/report.html"
    assert_equal 404, last_response.status
    assert_equal %w[report.html chart.png], AuditEvent.where(action: "run.output_downloaded").order(:id).map { it.data["name"] }
  end

  test "signed out, a download redirects to sign-in" do
    run = run_with_outputs
    get "/runs/#{run.id}/outputs/report.html"
    assert last_response.redirect?
    assert_equal "/session/new", URI(last_response.location).path
  end

  test "GET /api/runs/:id lists the outputs for an owner's and a viewer's token; a file comes as an attachment to an operator's" do
    run = run_with_outputs
    owner = ApiToken.issue(user: users(:owner), name: "owner-script")
    viewer = ApiToken.issue(user: users(:viewer), name: "viewer-script")

    [owner, viewer].each do |token|
      get "/api/runs/#{run.id}", {}, bearer(token.token)
      assert_equal 200, last_response.status
      assert_equal [run.id, "support-triage", "done", {"ok" => true}, false], json.values_at("id", "agent", "status", "result", "purged")
      assert_equal run.finished_at.utc.iso8601, json["finished_at"]
      assert_equal({"name" => "chart.png", "type" => "image/png", "size" => 5, "path" => "/api/runs/#{run.id}/outputs/chart.png"}, json["outputs"].first)
      assert_equal %w[chart.png long.txt report.html], json["outputs"].map { it["name"] }
    end

    get "/api/runs/#{run.id}/outputs/report.html", {}, bearer(viewer.token)
    assert_equal [403, {"error" => "forbidden"}], [last_response.status, json]
    assert_nil AuditEvent.find_by(action: "run.output_downloaded")

    operator = ApiToken.issue(user: users(:operator), name: "operator-script")
    get "/api/runs/#{run.id}/outputs/report.html", {}, bearer(operator.token)
    assert_equal [200, HTML, "nosniff"], [last_response.status, last_response.body, last_response.headers["x-content-type-options"]]
    assert_equal %(attachment; filename="report.html"), last_response.headers["content-disposition"]
    assert_equal users(:operator), AuditEvent.where(action: "run.output_downloaded").last.actor

    get "/api/runs/#{run.id}/outputs/missing.txt", {}, bearer(operator.token)
    assert_equal [404, {"error" => "not_found"}], [last_response.status, json]
    get "/api/runs/0", {}, bearer(viewer.token)
    assert_equal [404, {"error" => "not_found"}], [last_response.status, json]

    viewer.revoke!(by: users(:viewer))
    get "/api/runs/#{run.id}", {}, bearer(viewer.token)
    assert_equal 401, last_response.status
  end

  test "a ?wait reply that finished lists the outputs without their content" do
    run = run_with_outputs
    reception = Trigger::Reception.new(status: 202, body: {"run_id" => run.id}, run:, delivery: nil)

    answer = App.new(Rack::MockRequest.env_for("/hooks/x?wait=1")).send(:hook_wait, reception, 1)

    assert_equal 200, answer.status
    assert_equal [run.id, "done", {"ok" => true}], answer.body.values_at("run_id", "status", "result")
    assert_equal [{"name" => "chart.png", "type" => "image/png", "size" => 5}, {"name" => "long.txt", "type" => "text/plain", "size" => 70_000},
      {"name" => "report.html", "type" => "text/html", "size" => HTML.bytesize}], answer.body["outputs"]
  end
end
