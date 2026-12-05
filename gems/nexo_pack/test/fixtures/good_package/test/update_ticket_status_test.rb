require_relative "test_helper"

class UpdateTicketStatusTest < Minitest::Test
  def test_refuses_to_close
    assert_equal({error: "closing is not allowed"}, UpdateTicketStatus.new.execute(ticket: "LIN-1", status: "closed"))
  end
end
