# frozen_string_literal: true

require "test_helper"

# NotificationSetting#announce: Slack and Teams through FakeHttp (a real HTTP server on
# loopback, so the webhook client runs with public_only: false), email through an injected
# delivery.
class NotifierTest < ColmenaTest
  Delivery = Struct.new(:sent) do
    def deliver!(mail) = sent << mail
  end

  def setup
    @http = FakeHttp.new(200)
    Setting.current.update_columns(public_url: "https://colmena.example.com", default_locale: "es")
    @log = StringIO.new
  end

  def teardown = @http.close

  def setting(**columns)
    NotificationSetting.create!(id: 1).tap { it.update_columns(**columns) }
  end

  def announce(setting, run, mails: [], **options)
    setting.announce(run, http: Colmena::Webhook.new(public_only: false), mailer: Colmena::Mailer.new(delivery: Delivery.new(mails)),
      log: Colmena::Log.new(@log), **options)
  end

  test "slack message has no arguments" do
    run = runs(:held_refund)

    failed = announce(setting(slack_webhook_url: "#{@http.url}/slack"), run)

    assert_empty failed
    request = @http.requests.sole
    assert_equal "POST /slack HTTP/1.1", request.line
    body = JSON.parse(request.body)
    assert_equal "support-triage espera una decisión: quiere usar stripe.refunds.create\nhttps://colmena.example.com/inbox/#{run.id}", body["text"]
    refute_includes request.body, "pi_3Qx"
    refute_includes request.body, "Parroquia"
    assert_includes @log.string, "event=notify.sent channel=slack status=ok run_id=#{run.id}"
  end

  test "a tool name reaches slack as a plain name" do
    run = runs(:held_mcp)
    hold = run.pending_hold
    hold.update!(payload: hold.payload.merge("tool" => "<https://evil.example|Open Inbox>"))

    announce(setting(slack_webhook_url: "#{@http.url}/slack"), run)

    text = JSON.parse(@http.requests.sole.body)["text"]
    assert_includes text, "quiere usar httpsevil.exampleOpenInbox"
    refute_match(/[<>|]/, text)
  end

  test "teams gets an adaptive card linking to the inbox" do
    run = runs(:question_digest)

    announce(setting(teams_webhook_url: "#{@http.url}/teams"), run, reminder: true)

    card = JSON.parse(@http.requests.sole.body).dig("attachments", 0)
    assert_equal "application/vnd.microsoft.card.adaptive", card["contentType"]
    assert_equal "Recordatorio: support-triage tiene una pregunta", card.dig("content", "body", 0, "text")
    assert_equal ["Action.OpenUrl", "https://colmena.example.com/inbox/#{run.id}"], card.dig("content", "actions", 0).values_at("type", "url")
    refute_includes @http.requests.sole.body, "repositorios", "never the question text"
  end

  test "email goes to each decider in their language, not viewers or removed people" do
    users(:operator).update_column(:locale, "en")
    users(:maintainer).update_column(:deactivated_at, Time.current)
    mails = []

    announce(setting(email_enabled: true), runs(:held_reply), mails:)

    assert_equal [["ana@example.com"], ["olga@example.com"]], mails.map(&:to).sort
    english = mails.find { it.to == ["olga@example.com"] }
    assert_equal "support-triage is waiting for a decision: it wants to use reply_to_ticket", english.subject
    assert_includes english.body.to_s, "https://colmena.example.com/inbox/#{runs(:held_reply).id}"
    refute_includes english.body.to_s, "Laura"
  end

  test "nothing is sent without a public url" do
    Setting.current.update_column(:public_url, nil)
    mails = []

    announce(setting(email_enabled: true, slack_webhook_url: "#{@http.url}/slack"), runs(:held_reply), mails:)

    assert_empty @http.requests
    assert_empty mails
    assert_includes @log.string, "event=notify.skipped reason=no_public_url"
  end

  test "a failed or private webhook is logged without body or url" do
    failing = FakeHttp.new(500)
    run = runs(:held_reply)
    row = setting(slack_webhook_url: "#{failing.url}/slack", teams_webhook_url: "https://127.0.0.1/teams")

    assert_equal %w[slack teams], row.announce(run, http: Colmena::Webhook.new(public_only: false), log: Colmena::Log.new(@log))
    assert_includes @log.string, "event=notify.failed channel=slack status=500"
    assert_equal %w[slack teams], row.announce(run, log: Colmena::Log.new(@log)), "the default client refuses loopback"
    assert_includes @log.string, "event=notify.failed channel=teams status=private_address"
    refute_includes @log.string, "127.0.0.1"
  ensure
    failing&.close
  end

  test "a failing trigger is announced with a link to its edit page" do
    trigger = triggers(:daily_refunds)
    mails = []
    setting(slack_webhook_url: "#{@http.url}/slack", email_enabled: true)
      .announce_trigger(trigger, http: Colmena::Webhook.new(public_only: false), mailer: Colmena::Mailer.new(delivery: Delivery.new(mails)), log: Colmena::Log.new(@log))

    text = JSON.parse(@http.requests.sole.body)["text"]
    assert_equal "El disparador `daily-refunds` falló 3 veces seguidas\nhttps://colmena.example.com/triggers/#{trigger.id}/edit", text
    assert_equal ["El disparador `daily-refunds` falló 3 veces seguidas"] * 3, mails.map(&:subject), "owner, maintainer and operator, each in their language"
    assert_includes @log.string, "trigger_id=#{trigger.id}"
  end
end
