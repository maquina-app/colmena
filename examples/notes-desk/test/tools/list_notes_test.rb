require_relative "../test_helper"
require_relative "../../tools/list_notes"

class ListNotesTest < Minitest::Test
  def test_execute_answers
    assert_equal "list_notes received hello", ListNotes.new.execute(query: "hello")
  end
end
