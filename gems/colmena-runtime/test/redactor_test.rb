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
    ["4111 1111 1111 1112", "032180000118359718", "GB82 WEST 1234 5698 7654 33", "2026-12-06 10:30:00", "v1.2.3", "Foo::Bar",
      "4111 1111 1111 1112 12/26", "41111111111111111234", "GB82 WEST 1234 5698 7654 33 ABC"].each do
      assert_equal it, redactor.redact(it)
    end
  end

  def test_a_card_or_iban_followed_or_preceded_by_more_text
    {
      CARD => "<CARD_1>", "#{CARD} 12/26" => "<CARD_1> <CARD_DETAIL_1>", "4111111111111111 123" => "<CARD_1> <CARD_DETAIL_1>",
      "DE89 3704 0044 0532 0130 00" => "<IBAN_1>", "DE89 3704 0044 0532 0130 00 ABC" => "<IBAN_1> ABC",
      "DE89 3704 0044 0532 0130 00 12" => "<IBAN_1> 12", "cvv 123 #{CARD}" => "cvv 123 <CARD_1>",
      "#{CARD} #{CARD}" => "<CARD_1> <CARD_1>", "#{CARD} #{CARD} 12/26" => "<CARD_1> <CARD_1> <CARD_DETAIL_1>",
      "#{CARD} 555 123 4567" => "<CARD_1> <PHONE_1>", "cvv 123-4111-1111-1111-1111" => "cvv 123-<CARD_1>",
      "#{CARD} exp. date 12/26 cvv 123" => "<CARD_1> exp. date <CARD_DETAIL_1> cvv <CARD_DETAIL_2>",
      "#{CARD} valid thru 12/2026" => "<CARD_1> valid thru <CARD_DETAIL_1>",
      "#{CARD} 2001:db8::1" => "<CARD_1> <IP_1>", "#{CARD}, 2001::1" => "<CARD_1>, <IP_1>", "#{CARD} cvv 123: ok" => "<CARD_1> cvv <CARD_DETAIL_1>: ok"
    }.each { |plain, redacted| assert_equal redacted, Colmena::Redactor.new.redact(plain), plain }
  end

  def test_expiry_and_cvv_after_a_card_restore_exactly
    redactor = Colmena::Redactor.new
    text = "#{CARD}, exp 12/26 cvv 123; again #{CARD} and ñ"

    assert_equal "<CARD_1>, exp <CARD_DETAIL_1> cvv <CARD_DETAIL_2>; again <CARD_1> and ñ", redactor.redact(text)
    assert_equal text, redactor.restore(redactor.redact(text))
    assert_equal "12/26", redactor.restore("<CARD_DETAIL_1>")
  end

  # An invalid IBAN's digits are still a card when they pass Luhn (the old greedy match hid this one).
  def test_a_card_inside_an_invalid_iban_is_a_card
    assert_equal "DE89 <CARD_1> ABC", Colmena::Redactor.new.redact("DE89 3704 0044 0532 0130 01 ABC")
  end

  # One-digit groups fail Luhn at every start, so each is retried shorter: the cost must still grow
  # linearly (a ratio, so a loaded machine doesn't fail it).
  def test_a_failed_match_retries_in_linear_time
    small, large = ["1 " * 5_000, "1 " * 50_000].map do |text|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal text, Colmena::Redactor.new.redact(text)
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end

    assert_operator large, :<, small * 30, "10 KB took #{small.round(3)} s, 100 KB #{large.round(3)} s"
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

  def test_seeded_values_are_replaced_case_insensitively_longest_first_before_patterns
    redactor = Colmena::Redactor.new
    redactor.seed("Ana Pérez", "NAME")
    redactor.seed("Ana Pérez García", "NAME")
    redactor.seed("Calle Luna 5, ana@example.com", "ADDRESS")

    text = redactor.redact("ANA PÉREZ GARCÍA lives at calle luna 5, ana@example.com; ana pérez agrees. bea@example.com")

    assert_equal "<NAME_1> lives at <ADDRESS_1>; <NAME_2> agrees. <EMAIL_1>", text
    assert_equal({"to" => "ANA PÉREZ GARCÍA", "at" => "calle luna 5, ana@example.com"}, redactor.restore({"to" => "<NAME_1>", "at" => "<ADDRESS_1>"}))
    assert_equal "ana pérez", redactor.restore("<NAME_2>")
  end

  def test_a_seed_matches_whole_words_and_restores_the_exact_text_it_replaced
    redactor = Colmena::Redactor.new
    redactor.seed("Ana", "NAME")

    text = redactor.redact("cat /srv/banana/ANA.txt and analysis")
    assert_equal "cat /srv/banana/<NAME_1>.txt and analysis", text
    assert_equal "cat /srv/banana/ANA.txt and analysis", redactor.restore(text)

    assert_equal "<NAME_2> said hi", redactor.redact("Ana said hi")
    assert_equal "Ana", redactor.restore("<NAME_2>")
    assert_equal "<NAME_1>", redactor.redact("ANA")
    assert_equal "ANA", redactor.restore("<NAME_1>")
  end

  def test_seed_takes_known_kinds_and_strings_of_three_characters_or_more
    redactor = Colmena::Redactor.new
    redactor.seed("Bo", "NAME")
    redactor.seed("Mateo", "SECRET")
    redactor.seed(12_345, "ID")
    redactor.seed("A-1234", "ID")
    redactor.seed("ana@example.com", "EMAIL")
    redactor.seed("Pedro, see the note", "TEXT")

    assert_equal "Bo and Mateo: <ID_1>, <EMAIL_1>, 12345, <TEXT_1>",
      redactor.redact("Bo and Mateo: a-1234, ANA@example.com, 12345, pedro, see the note")
  end

  def test_seeding_leaves_placeholders_and_verbatim_keys_alone
    redactor = Colmena::Redactor.new
    redactor.seed("name", "TEXT")
    redactor.seed("call_77", "ID")

    assert_equal "<NAME_9> and <TEXT_1>", redactor.redact("<NAME_9> and name")
    payload = {input: [{type: "function_call", call_id: "call_77", name: "name", arguments: %({"id":"call_77"})}]}
    redactor.redact_request!(payload)
    assert_equal ["call_77", "name", %({"id":"<ID_1>"})], payload[:input].first.values_at(:call_id, :name, :arguments)
  end

  def test_execute_seeds_the_declared_personal_data
    bodies = stub_model(function_call("lookup_customer", email: "<NAME_1>"), reply("Done for <NAME_1>."))
    payload = {"customer" => {"name" => "Lucía Fernández", "note" => "Lucía Fernández asked twice"}}

    execute(payload, :run_id => "run_seeded", "pii" => [["Lucía Fernández", "NAME"], ["x", "NAME"], "junk", [1, "ID"]])

    bodies.each { refute_includes it, "Lucía Fernández" }
    assert_includes bodies.first, "<NAME_1> asked twice"
    assert_equal "Lucía Fernández", LookupCustomer.received, "the tool gets the real value back"
  end
end
