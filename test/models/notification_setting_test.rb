# frozen_string_literal: true

require "test_helper"

class NotificationSettingTest < ColmenaTest
  PUBLIC = FakeResolver.new(["93.184.216.34"])
  SLACK = "https://hooks.slack.com/services/T000/B000/abcdefSECRET"

  def save(params, resolver: PUBLIC, mailer: Colmena::Mailer.new(env: {"RACK_ENV" => "production"}))
    @setting ||= NotificationSetting.current
    @setting.update_by(params, by: users(:owner), resolver:, mailer:)
  end

  test "https only and public addresses only" do
    refute save({"slack_webhook_url" => "http://hooks.slack.com/services/x"})
    assert @setting.errors.added?(:slack_webhook_url, :https_only)
    refute save({"teams_webhook_url" => "https://internal.example/hook"}, resolver: FakeResolver.new(["10.0.0.7"]))
    assert @setting.errors.of_kind?(:teams_webhook_url, :private_address)
    assert_equal 0, NotificationSetting.count
  end

  test "control characters and long urls are refused" do
    refute save({"slack_webhook_url" => "https://hooks.slack.com/a‮b"})
    assert @setting.errors.added?(:slack_webhook_url, :hidden_characters)
    refute save({"slack_webhook_url" => "https://hooks.slack.com/#{"a" * 2048}"})
    assert @setting.errors.of_kind?(:slack_webhook_url, :too_long)
  end

  test "the hint is derived and never holds the url" do
    assert save({"slack_webhook_url" => SLACK, "reminder_minutes" => "30"})

    setting = NotificationSetting.current
    assert_equal ["hooks.slack.com/services/…", SLACK, 30], [setting.slack_webhook_hint, setting.slack_webhook_url, setting.reminder_minutes]
    refute_includes setting.slack_webhook_hint, "SECRET"
    event = AuditEvent.last
    assert_equal ["notifications.updated", {"changed" => %w[slack_webhook_url reminder_minutes]}], [event.action, event.data]
    assert_equal "webhook de Slack, recordatorio", event.detail
  end

  test "a blank url keeps the stored one and remove clears it" do
    assert save({"slack_webhook_url" => SLACK})
    assert save({"slack_webhook_url" => "", "reminder_minutes" => ""})
    assert_equal SLACK, NotificationSetting.current.slack_webhook_url

    assert save({"remove_slack" => "1"})
    assert_nil NotificationSetting.current.slack_webhook_url
    assert_nil NotificationSetting.current.slack_webhook_hint
  end

  test "reminder minutes are 30, 120 or never" do
    refute save({"reminder_minutes" => "45"})
    assert @setting.errors.added?(:reminder_minutes, :inclusion, value: 45)
    refute save({"reminder_minutes" => "soon"})
    assert save({"reminder_minutes" => "120"})
  end

  test "email can't be enabled without smtp" do
    refute save({"email_enabled" => "1"})
    assert @setting.errors.added?(:email_enabled, :smtp_missing)
    assert save({"email_enabled" => "1"}, mailer: Colmena::Mailer.new(env: {"COLMENA_SMTP_URL" => "smtp://u:p@mail.example.com:587"}))
  end

  test "a save without email_enabled leaves email as it was" do
    @setting = NotificationSetting.create!(id: 1)
    @setting.update_column(:email_enabled, true)

    assert save({"reminder_minutes" => "30"})
    assert @setting.reload.email_enabled?
    assert save({"email_enabled" => "0"})
    refute @setting.reload.email_enabled?
  end

  test "the mailer reads smtp settings from the url" do
    mailer = Colmena::Mailer.new(env: {"COLMENA_SMTP_URL" => "smtp://ana%40x.mx:p%40ss@mail.example.com:2525", "COLMENA_MAIL_FROM" => "bandeja@x.mx"})
    settings = mailer.send(:delivery).settings

    assert_equal ["mail.example.com", 2525, "ana@x.mx", "p@ss", :auto, 5, 5], settings.values_at(:address, :port, :user_name, :password, :enable_starttls, :open_timeout, :read_timeout)
    assert_equal "bandeja@x.mx", mailer.from
    refute Colmena::Mailer.new(env: {"RACK_ENV" => "production"}).configured?
    assert Colmena::Mailer.new(env: {"RACK_ENV" => "development"}).configured?, "development writes to tmp/letter_opener"
  end
end
