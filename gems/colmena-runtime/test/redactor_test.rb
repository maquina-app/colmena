# frozen_string_literal: true

require "test_helper"

class RedactorTest < Minitest::Test
  include ColmenaRuntimeTest

  EMAIL = "ana.perez@example.com"
  PHONE = "+52 55 1234 5678"
  CLABE = "032180000118359719"
  CARD = "4111 1111 1111 1111"

  def test_model_never_sees_planted_pii
    bodies = stub_model(function_call("lookup_customer", email: "<EMAIL_1>"), reply("Done for <EMAIL_1>."))
    payload = {"email" => EMAIL, "phone" => PHONE, "clabe" => CLABE, "card" => CARD}

    lines = execute(payload, run_id: "run_pii")

    assert_equal 2, bodies.size
    assert_includes bodies.first, "<EMAIL_1>"
    bodies.each { |body| [EMAIL, PHONE, "55 1234 5678", CLABE, CARD].each { refute_includes body, it } }
    assert_equal EMAIL, LookupCustomer.received
    relayed = lines.select { %w[event message result].include?(it["type"]) }.map { JSON.generate(it) }
    refute_empty relayed
    relayed.each { |line| [EMAIL, PHONE, CLABE, CARD].each { refute_includes line, it } }
    assert(lines.any? { it["type"] == "event" && it["kind"] == "tool" && it.dig("payload", "summary").include?("<EMAIL_1>") })
    assert_equal({"type" => "result", "run_id" => "run_pii", "status" => "done", "result" => {"reply" => "Done for <EMAIL_1>."}, "error" => nil}, lines.last)
  end

  def test_mcp_result_redacted
    ColmenaRuntimeTest::FindContact.reply = "Contact luis.mora@example.com, phone 55 8765 4321"
    bodies = stub_model(function_call("find_contact", email: "<EMAIL_1>"), reply("Found."))

    lines = execute({"email" => EMAIL}, run_id: "run_mcp")

    assert_equal EMAIL, ColmenaRuntimeTest::FindContact.received
    assert_includes bodies.last, "<EMAIL_2>"
    assert_includes bodies.last, "<PHONE_1>"
    refute_includes bodies.last, "luis.mora@example.com"
    refute_includes bodies.last, "55 8765 4321"
    tool = lines.find { it["type"] == "event" && it["kind"] == "tool" }
    assert_equal({"name" => "find_contact", "ok" => true, "summary" => "Contact <EMAIL_2>, phone <PHONE_1>"}, tool["payload"])
    assert_equal "done", lines.last["status"]
  end

  def test_same_value_same_placeholder_and_restore
    redactor = Colmena::Redactor.new
    text = redactor.redact("#{EMAIL} wrote; reply to #{EMAIL} or bea@example.com")

    assert_equal "<EMAIL_1> wrote; reply to <EMAIL_1> or <EMAIL_2>", text
    assert_equal({"to" => [EMAIL]}, redactor.restore({"to" => ["<EMAIL_1>"]}))
    assert_equal "<EMAIL_9>", redactor.restore("<EMAIL_9>")
  end

  def test_each_kind
    redactor = Colmena::Redactor.new
    {
      "card #{CARD}" => "card <CARD_1>", "clabe #{CLABE}" => "clabe <CLABE_1>",
      "iban DE89 3704 0044 0532 0130 00" => "iban <IBAN_1>", "rfc GODE561231GR8" => "rfc <RFC_1>",
      "curp GODE561231HDFRRN09" => "curp <CURP_1>", "call #{PHONE}" => "call <PHONE_1>",
      "key sk-proj-abcdefghijklmnop1234" => "key <API_KEY_1>", "key AKIAIOSFODNN7EXAMPLE" => "key <API_KEY_2>",
      "host 10.20.30.40" => "host <IP_1>", "host 2001:db8::1" => "host <IP_2>"
    }.each { |plain, redacted| assert_equal redacted, redactor.redact(plain), plain }
  end

  def test_checksums_keep_lookalikes
    redactor = Colmena::Redactor.new
    ["4111 1111 1111 1112", "032180000118359718", "DE89 3704 0044 0532 0130 01", "2026-12-06 10:30:00", "v1.2.3", "Foo::Bar"].each do
      assert_equal it, redactor.redact(it)
    end
  end

  def test_request_ids_stay_verbatim
    redactor = Colmena::Redactor.new
    payload = {input: [{type: "function_call", call_id: "call_5512345678", arguments: %({"email":"#{EMAIL}"})}]}

    redactor.redact_request!(payload)

    assert_equal "call_5512345678", payload[:input].first[:call_id]
    assert_equal %({"email":"<EMAIL_1>"}), payload[:input].first[:arguments]
  end

  def test_only_a_whole_data_url_skips_redaction
    redactor = Colmena::Redactor.new
    image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    assert_equal image, redactor.redact(image)
    assert_equal "data:x;base64, write to <EMAIL_1>", redactor.redact("data:x;base64, write to #{EMAIL}")
  end
end
