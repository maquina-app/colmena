# frozen_string_literal: true

require "test_helper"

class WorkerRunTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_cancel_stops_the_run_at_its_next_step
    service = ColmenaRuntimeTest.service
    requests = 0
    stub_request(:post, RESPONSES).to_return do
      requests += 1
      service.handle("type" => "cancel", "run_id" => "run_cancel")
      {status: 200, headers: {"Content-Type" => "application/json"}, body: JSON.generate(
        id: "resp_1", object: "response", status: "completed", model: "gpt-4.1-mini",
        output: [function_call("lookup_customer", email: "x")], usage: {input_tokens: 1, output_tokens: 1}
      )}
    end

    lines = execute({}, run_id: "run_cancel")

    assert_equal 1, requests
    assert_equal({"type" => "result", "run_id" => "run_cancel", "status" => "cancelled", "result" => nil, "error" => nil}, lines.last)
  end

  def test_failure_reports_the_class_only
    stub_request(:post, RESPONSES).to_return(status: 500, body: %({"error":{"message":"ana@example.com broke it"}}))

    lines = execute({}, run_id: "run_fail")

    assert_equal "failed", lines.last["status"]
    assert_match(/\ARubyLLM::\w+Error\z/, lines.last["error"])
  end

  def test_cost_is_a_decimal_string
    assert_equal ["0.0000096", "0.0042", "1.0", nil], [9.6e-06, 0.0042, 1, nil].map { Colmena::Worker::Run.cost(it) }
  end
end
