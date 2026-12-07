require_relative "../test_helper"
require_relative "../../tools/save_note"

class SaveNoteTest < Minitest::Test
  def test_execute_answers
    assert_equal "save_note received hello", SaveNote.new.execute(query: "hello")
  end
end
