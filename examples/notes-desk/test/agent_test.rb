require_relative "test_helper"

class NotesDeskTest < Minitest::Test
  def test_replies_with_the_model_answer
    RubyLLM::Test.stub_response("Done.")

    run = NotesDesk.run(text: "Hello")

    assert_equal "done", run.status
    assert_equal "Done.", run.result["reply"]
  end
end
