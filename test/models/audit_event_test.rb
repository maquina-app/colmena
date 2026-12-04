# frozen_string_literal: true

require "test_helper"

class AuditEventTest < ColmenaTest
  test "records actor and subject" do
    event = AuditEvent.record!(actor: users(:owner), action: "user.role_changed", subject: users(:viewer),
      data: {from: "viewer", to: "operator"})

    assert_equal users(:owner), event.reload.actor
    assert_equal users(:viewer), event.subject
    assert_equal({"from" => "viewer", "to" => "operator"}, event.data)
    assert_equal :ok, event.state
  end

  test "an unknown action raises" do
    assert_raises(ArgumentError) { AuditEvent.record!(actor: nil, action: "user.hacked", subject: nil) }
  end

  test "recent pages newest first" do
    3.times { AuditEvent.record!(actor: nil, action: "sign_in.failures", subject: users(:viewer)) }
    first_page, more = AuditEvent.recent(page: 1, per: 2)
    second_page, last = AuditEvent.recent(page: 2, per: 2)

    assert_equal 2, first_page.size
    assert more
    assert_equal 1, second_page.size
    refute last
    assert_equal :fail, first_page.first.state
  end
end
