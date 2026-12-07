require_relative "../test_helper"
require_relative "../../tools/list_notes"

class ListNotesTest < Minitest::Test
  def test_execute_lists_matching_titles
    assert_equal "On-call rotation", ListNotes.new.execute(query: "on-call")
    assert_equal "No notes match.", ListNotes.new.execute(query: "payroll")
  end
end
