require_relative "test_helper"

class HelloTest < Minitest::Test
  def test_replies_with_the_model_answer
    RubyLLM::Test.stub_response("Done.")

    run = Hello.run(text: "Hello")

    assert_equal "done", run.status
    assert_equal "Done.", run.result["reply"]
  end
end
