# frozen_string_literal: true

require "test_helper"

class TriggerTest < ColmenaTest
  def daily = triggers(:daily_refunds)

  def due(trigger = daily)
    trigger.update_column(:next_fire_at, 1.minute.ago)
    trigger.reload
  end

  test "fire is compare and set" do
    stale = due
    copy = Trigger.find(stale.id)

    assert_difference -> { Run.count }, 1 do
      assert stale.fire!(now: Time.current)
    end
    assert_no_difference -> { Run.count } do
      refute copy.fire!(now: Time.current), "the slot was already claimed"
    end
    run = Run.last
    assert_equal ["schedule", true, stale.id, nil, package_versions(:triage_140)], [run.source, run.trusted_input, run.trigger_id, run.started_by, run.package_version]
  end

  test "fire sends the saved input" do
    daily.update!(input_text: %({"days": 2}))
    due.fire!(now: Time.current)
    assert_equal({"days" => 2}, Run.last.payload)
  end

  test "fire without an active version starts nothing" do
    packages(:support_triage).update_column(:active_version_id, nil)
    log = StringIO.new
    assert_no_difference -> { Run.count } do
      assert due.fire!(now: Time.current, log: Colmena::Log.new(log))
    end
    assert_includes log.string, "trigger.no_active_version"
    assert_operator daily.reload.next_fire_at, :>, Time.current
  end

  test "three failed runs make the trigger failing and announce it once, done resets" do
    published = []
    broadcaster = Struct.new(:messages) { def publish(channel, message) = messages << [channel, message] }.new(published)
    runs = 4.times.map { Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "schedule", trigger: daily) }
    runs.each { Run.claim(it.id) }

    runs[0].reload.finish!("failed", broadcaster:)
    runs[1].reload.finish!("interrupted", broadcaster:)
    refute daily.reload.failing?
    runs[2].reload.finish!("failed", broadcaster:)
    assert daily.reload.failing?
    assert_equal %w[failed failing], daily.status
    runs[3].reload.finish!("failed", broadcaster:)

    assert_equal [{trigger_failing: daily.id}], published.select { it.first == "notifications" }.map(&:last).select { it.key?(:trigger_failing) }
    assert_equal runs.map { {run_failed: it.id} }, published.select { it.first == "notifications" }.map(&:last).select { it.key?(:run_failed) }
    assert_equal 4, daily.reload.consecutive_failures

    done = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, trigger: daily)
    Run.claim(done.id)
    done.reload.finish!("done", broadcaster:)
    assert_equal 0, daily.reload.consecutive_failures
  end

  test "a cancelled run leaves the streak alone" do
    daily.update_column(:consecutive_failures, 2)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, trigger: daily)
    Run.claim(run.id)
    run.reload.finish!("cancelled")
    assert_equal 2, daily.reload.consecutive_failures
  end

  test "a stripe or linear webhook needs a pasted secret" do
    %w[stripe linear].each do |verifier|
      trigger = Trigger.create_from({"kind" => "webhook", "name" => "hook-#{verifier}", "package_id" => packages(:support_triage).id, "verifier" => verifier, "secret" => " "}, by: users(:maintainer))
      refute trigger.persisted?
      assert trigger.errors[:secret_value].any?, verifier
    end

    trigger = Trigger.create_from({"kind" => "webhook", "name" => "stripe-payments", "package_id" => packages(:support_triage).id, "verifier" => "stripe", "secret" => "whsec_pasted_value_1234"}, by: users(:maintainer))
    assert trigger.persisted?
    assert_nil trigger.revealed_secret
    assert_equal ["whsec_pasted_value_1234", "webhook", "webhook-#{trigger.id}"], [trigger.secret.value, trigger.secret.scope, trigger.secret.name]
  end

  test "a generated secret is col_whsec_ and the slug carries the verifier prefix" do
    trigger = Trigger.create_from({"kind" => "webhook", "name" => "gh-push", "package_id" => packages(:support_triage).id, "verifier" => "github", "slug" => "mine"}, by: users(:owner))

    assert_match(/\Agh-\h{10}\z/, trigger.slug)
    assert_match(/\Acol_whsec_\w{32}\z/, trigger.revealed_secret)
    assert_equal trigger.revealed_secret, trigger.secret.value
    refute trigger.trusted_input, "webhooks default to untrusted"
    assert_equal({"name" => "gh-push", "kind" => "webhook"}, AuditEvent.last.data)
    assert_equal "trigger.created", AuditEvent.last.action
  end

  test "names are unique, short and lowercase" do
    %w[daily-refunds Daily x_y].push("a" * 61, "").each do |name|
      trigger = Trigger.new(daily.attributes.except("id", "name", "created_at", "updated_at").merge("name" => name))
      refute trigger.valid?, name
    end
  end

  test "resume clears the streak and skips paused time" do
    trigger = daily
    trigger.pause!(by: users(:owner))
    trigger.update_columns(consecutive_failures: 5, next_fire_at: 3.days.ago)
    assert_equal %w[off paused], trigger.status

    trigger.resume!(by: users(:owner))
    assert_equal 0, trigger.reload.consecutive_failures
    assert_operator trigger.next_fire_at, :>, Time.current
    assert_equal %w[trigger.paused trigger.resumed], AuditEvent.order(:id).last(2).map(&:action)
  end

  test "remove deletes the deliveries and the secret and keeps the runs" do
    trigger = triggers(:linear_issues)
    run = Run.start!(version: package_versions(:triage_140), payload: {}, started_by: nil, source: "webhook", trigger:)
    trigger.deliveries.create!(status: "accepted", delivery_id: "d1", run:, received_at: Time.current)
    secret_id = trigger.secret_id

    trigger.remove!(by: users(:owner))

    assert_nil run.reload.trigger_id
    assert_equal 0, Delivery.where(trigger_id: trigger.id).count
    refute Secret.exists?(secret_id)
    assert_equal ["trigger.deleted", {"name" => "linear-issues"}], [AuditEvent.last.action, AuditEvent.last.data]
  end

  test "update records the changed fields" do
    assert daily.update_from({"name" => "daily-refunds", "package_id" => daily.package_id, "cron" => "0 10 * * *", "time_zone" => "America/Mexico_City", "input" => %({"a": 1}), "overlap" => "skip"}, by: users(:maintainer))
    assert_equal %w[cron input], AuditEvent.last.data["changed"].sort
  end

  test "a trigger can't be created for, or moved to, an agent with no active version" do
    idle = Package.create!(name: "idle-agent")

    trigger = Trigger.create_from({"kind" => "webhook", "name" => "idle-hook", "package_id" => idle.id, "verifier" => "colmena"}, by: users(:maintainer))
    refute trigger.persisted?
    assert_equal [:agent_not_runnable], trigger.errors.details[:package].map { it[:error] }

    schedule = daily
    refute schedule.update_from({"name" => schedule.name, "package_id" => idle.id, "cron" => schedule.cron, "time_zone" => schedule.time_zone, "overlap" => "skip"}, by: users(:maintainer))
    assert_equal ["Ese agente no tiene versión activa. Activa una en su página primero."], schedule.errors[:package]
  end

  test "a trigger whose agent lost its active version can still be edited" do
    schedule = daily
    schedule.package.update_column(:active_version_id, nil)

    assert schedule.update_from({"name" => "daily-renamed", "package_id" => schedule.package_id, "cron" => schedule.cron, "time_zone" => schedule.time_zone, "overlap" => "skip"}, by: users(:maintainer))
  end
end
