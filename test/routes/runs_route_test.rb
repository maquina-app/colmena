# frozen_string_literal: true

require "test_helper"

class RunsRouteTest < RouteTest
  def active = package_versions(:triage_140)

  def queued(by: users(:owner), payload: {"ticket" => 7}) = Run.start!(version: active, payload:, started_by: by)

  def failed_run
    run = queued
    Run.claim(run.id)
    run.reload.finish!("failed", error: "Nexo::Error")
    run.reload
  end

  test "run now queues a run and opens its page" do
    sign_in_as users(:operator)
    post "/agents/support-triage/runs", {"input" => %({"ticket": 7})}, SAME_ORIGIN

    run = Run.last
    assert last_response.redirect?
    assert_equal "/runs/#{run.id}", URI(last_response.location).path
    assert_equal({"ticket" => 7}, run.payload)
    assert_equal [active, users(:operator), "queued", "manual"], [run.package_version, run.started_by, run.status, run.source]
  end

  test "run now with blank input sends an empty object" do
    sign_in_as users(:owner)
    post "/agents/support-triage/runs", {"input" => "  "}, SAME_ORIGIN

    assert last_response.redirect?
    assert_equal({}, Run.last.payload)
  end

  test "run now invalid json is 422 with the dialog open" do
    users(:owner).update_column(:locale, "en")
    sign_in_as users(:owner)

    assert_no_difference -> { Run.count } do
      post "/agents/support-triage/runs", {"input" => "{nope"}, SAME_ORIGIN
    end
    assert_equal 422, last_response.status
    assert_includes last_response.body, "The input isn&#39;t valid JSON."
    assert_match(/<dialog[^>]*id="run-now-dialog"[^>]* open/, last_response.body)
    assert_includes last_response.body, "{nope"

    post "/agents/support-triage/runs", {"input" => "[1]"}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "The input must be a JSON object, in braces."

    post "/agents/support-triage/runs", {"input" => "x" * (Run::MAX_INPUT_BYTES + 1)}, SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, "The input is over 64 KB."
  end

  test "viewer cannot run, cancel or retry" do
    run = queued
    done = failed_run
    sign_in_as users(:viewer)

    post "/agents/support-triage/runs", {"input" => ""}, SAME_ORIGIN
    assert_equal 403, last_response.status
    post "/runs/#{run.id}/cancellation", {}, SAME_ORIGIN
    assert_equal 403, last_response.status
    assert run.reload.queued?
    post "/runs/#{done.id}/retries", {}, SAME_ORIGIN
    assert_equal 403, last_response.status

    get "/runs/#{run.id}"
    assert_equal 200, last_response.status
    refute_includes last_response.body, "cancel-dialog"
    get "/agents/support-triage"
    refute_includes last_response.body, "run-now-dialog"
  end

  test "run now without an active version is 404" do
    packages(:support_triage).update_column(:active_version_id, nil)
    sign_in_as users(:owner)
    post "/agents/support-triage/runs", {"input" => ""}, SAME_ORIGIN

    assert_equal 404, last_response.status
  end

  test "operator cancels a queued run" do
    run = queued
    sign_in_as users(:operator)
    post "/runs/#{run.id}/cancellation", {}, SAME_ORIGIN

    assert last_response.redirect?
    run.reload
    assert run.cancelled?
    assert_equal [users(:operator), "user"], [run.cancel_requested_by, run.cancel_reason]
    assert_equal %w[cancelled], run.events.map(&:kind)
  end

  test "retry creates a linked run on the active version" do
    run = failed_run
    sign_in_as users(:maintainer)
    post "/runs/#{run.id}/retries", {}, SAME_ORIGIN

    retried = Run.last
    assert_equal "/runs/#{retried.id}", URI(last_response.location).path
    assert_equal [run, "retry", run.payload, users(:maintainer)], [retried.retry_of, retried.source, retried.payload, retried.started_by]

    post "/runs/#{retried.id}/retries", {}, SAME_ORIGIN
    assert_equal "/runs/#{retried.id}", URI(last_response.location).path, "a queued run is not retried"
  end

  test "the list says why a run failed and offers Retry only when a second try usually works" do
    timeout = queued
    Run.claim(timeout.id)
    timeout.reload.finish!("failed", error: "execution expired (Net::ReadTimeout) after 60s")
    rejected = queued
    Run.claim(rejected.id)
    rejected.reload.finish!("failed", error: "Linear API returned 401 Unauthorized")
    owner = users(:owner)
    {"es" => ["Tiempo agotado", "Llave rechazada"], "en" => ["Timed out", "Key rejected"]}.each do |locale, (slow, key)|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs"
      body = last_response.body
      assert_includes body, %(<span data-row-list-part="sub" data-runs-part="reason-short">#{slow}</span>), locale
      assert_includes body, %(<span data-row-list-part="sub" data-runs-part="reason-short">#{key}</span>), locale
      assert_includes body, %(action="/runs/#{timeout.id}/retries" data-runs-part="row-action"), "a timeout is worth another try"
      refute_includes body, %(action="/runs/#{rejected.id}/retries"), "a rejected key fails again"
      assert_includes body, %(href="/runs/#{timeout.id}" data-mono="true" data-runs-part="row-link")
    end

    sign_in_as users(:viewer)
    get "/runs"
    refute_includes last_response.body, %(data-runs-part="row-action"), "a viewer can't retry"
  end

  test "the lede counts failed and interrupted runs apart, as the filter does, and a filter that finds nothing offers a way out" do
    failed = failed_run
    interrupted = queued
    Run.claim(interrupted.id)
    interrupted.reload.finish!("interrupted")
    owner = users(:owner)
    {"es" => ["1 falló, 1 interrumpida", "Ninguna ejecución coincide", "Quitar filtros"],
     "en" => ["1 failed, 1 interrupted", "No runs match", "Clear filters"]}.each do |locale, (counts, title, clear)|
      owner.update_column(:locale, locale)
      sign_in_as owner if locale == "es"
      get "/runs"
      assert_includes last_response.body, counts, locale
      get "/runs", {"status" => "cancelled"}
      assert_includes last_response.body, title, locale
      assert_includes last_response.body, %(<a href="/runs" data-component="button" data-variant="outline">#{clear}</a>), locale
    end
    assert failed
  end

  test "filters by status, agent and source" do
    first = queued
    failed = failed_run
    users(:owner).update_column(:locale, "en")
    sign_in_as users(:owner)

    get "/runs", {"status" => "failed"}
    assert_equal 200, last_response.status
    assert_includes last_response.body, %(href="/runs/#{failed.id}")
    refute_includes last_response.body, %(href="/runs/#{first.id}")
    assert_match(/<option value="failed" selected>/, last_response.body)

    get "/runs", {"agent" => "nobody"}
    assert_includes last_response.body, "No run matches these filters."

    get "/runs", {"source" => "manual", "agent" => "support-triage"}
    assert_includes last_response.body, %(href="/runs/#{first.id}")
    assert_includes last_response.body, %(href="/runs/#{failed.id}")
    assert_includes last_response.body, "1–2 of 2"
  end

  test "the list pages by id" do
    runs = Array.new(Run::PER_PAGE + 2) { queued }
    sign_in_as users(:viewer)

    get "/runs"
    assert_includes last_response.body, %(href="/runs/#{runs.last.id}")
    refute_includes last_response.body, %(href="/runs/#{runs.first.id}")
    assert_includes last_response.body, %(href="/runs?before=#{runs[2].id}")

    get "/runs", {"before" => runs[2].id}
    assert_includes last_response.body, %(href="/runs/#{runs.first.id}")
    assert_includes last_response.body, "51–52"
  end

  test "an unknown run is 404" do
    sign_in_as users(:viewer)
    get "/runs/999999"

    assert_equal 404, last_response.status
  end
end
