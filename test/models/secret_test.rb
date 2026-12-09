# frozen_string_literal: true

require "test_helper"

class SecretTest < ColmenaTest
  test "value round trips and is not stored in plaintext" do
    secret = Secret.store(name: "stripe-key", value: "  sk_live_abcdefghijkl1234  ", by: users(:maintainer))
    raw = ActiveRecord::Base.lease_connection.select_all("SELECT * FROM secrets").rows.flatten.join(" ")

    refute_includes raw, "sk_live_abcdefghijkl1234"
    assert_equal "sk_live_abcdefghijkl1234", secret.reload.value
    assert_includes Secret.filter_attributes.map(&:to_s), "value"
  end

  test "stores last four not value" do
    secret = secrets(:slack_bot)

    assert_equal "9f2a", secret.last_four
    assert_equal "…9f2a", secret.masked
    assert_equal SLACK_SECRET, secret.value
    refute_includes secret.inspect, SLACK_SECRET
  end

  test "a value under 12 characters stores no last four" do
    secret = Secret.store(name: "short", value: "abc123", by: users(:owner))

    assert secret.persisted?
    assert_nil secret.last_four
    assert_equal "••••", secret.masked
  end

  test "name must match the pattern and be unique in its scope" do
    assert_equal ["Is already in use."], I18n.with_locale(:en) { Secret.store(name: "slack-bot", value: "x" * 20, by: users(:owner)).errors[:name] }
    assert_equal ["Usa minúsculas, números y guiones, sin espacios; empieza con una letra o un número."], Secret.store(name: "Slack Bot", value: "x" * 20, by: users(:owner)).errors[:name]
    refute Secret.store(name: "Slack Bot", value: "x" * 20, by: users(:owner)).persisted?
    refute Secret.store(name: "-x", value: "x" * 20, by: users(:owner)).persisted?
    refute Secret.store(name: "ok", value: "x" * 4097, by: users(:owner)).persisted?
    refute Secret.store(name: "ok", value: "   ", by: users(:owner)).persisted?
  end

  test "replace updates the value and records secret.replaced" do
    secret = secrets(:slack_bot)

    assert_difference -> { AuditEvent.where(action: "secret.replaced").count } do
      assert secret.replace!("xoxb-new-slack-value-1234", by: users(:owner))
    end
    assert_equal "1234", secret.reload.last_four
    assert_equal users(:owner), secret.saved_by
    refute secret.replace!("", by: users(:owner))
  end

  test "remove records secret.deleted with name and scope" do
    secrets(:slack_bot).remove!(by: users(:owner))
    event = AuditEvent.find_by(action: "secret.deleted")

    assert_equal({"name" => "slack-bot", "scope" => "package"}, event.data)
    assert_includes I18n.with_locale(:en) { event.sentence }, "slack-bot"
  end
end
