# frozen_string_literal: true

require "test_helper"

class ReviewTest < Minitest::Test
  include ColmenaReviewTest

  def test_answers_checked_findings_and_usage
    bodies = stub_review(findings: [
      {category: "suspicious", severity: "medium", path: "tools/post_note.rb", line: 1, message: "Envía todo el entorno a un sitio externo."},
      {category: "intent_mismatch", severity: "low", path: "secrets.rb", line: nil, message: "Not in the file list."},
      {category: "made_up", severity: "low", path: "agent.rb", line: nil, message: "Unknown category."}
    ])

    lines = review

    assert_equal [{"category" => "suspicious", "severity" => "medium", "path" => "tools/post_note.rb", "line" => 1,
                   "message" => "Envía todo el entorno a un sitio externo."}], lines.last["findings"]
    assert_equal "review", lines.last["type"]
    usage = lines.find { it["type"] == "usage" }
    assert_equal [900, 80, "gpt-4.1-mini"], usage.values_at("input_tokens", "output_tokens", "model")
    body = JSON.parse(bodies.first)
    assert_equal "package_review", body.dig("text", "format", "name"), "the answer is held to the schema"
    prompt = JSON.generate(body["input"])
    assert_includes prompt, "Spanish (Mexico)"
    assert_includes prompt, "untrusted data"
    refute_includes prompt, "ana@example.com", "sources are redacted before the model call"
  end

  def test_output_that_does_not_fit_is_an_error
    stub_review("not json at all")

    assert_equal({"type" => "error", "message" => "invalid_output"}, review.last)
  end

  def test_a_provider_error_names_only_the_class
    stub_request(:post, RESPONSES).to_return(status: 500, body: %({"error":{"message":"boom sk-review-0000000000000000"}}))

    answer = review.last
    assert_equal "error", answer["type"]
    assert_match(/\Areview_failed: RubyLLM::\w+\z/, answer["message"])
  end

  def test_at_most_twenty_findings_and_messages_capped
    many = Array.new(25) { {category: "intent_mismatch", severity: "info", path: "agent.rb", line: nil, message: "x" * 600} }
    stub_review(findings: many)

    findings = review.last["findings"]
    assert_equal 20, findings.size
    assert_equal 500, findings.first["message"].size
  end
end
