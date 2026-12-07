require_relative "../test_helper"
require_relative "../../tools/save_note"

class SaveNoteTest < Minitest::Test
  def test_execute_confirms_the_note
    assert_equal "Saved the note \"Standup\" (5 characters).", SaveNote.new.execute(title: "Standup", body: "Done.")
  end
end
