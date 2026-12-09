# frozen_string_literal: true

require "test_helper"

class StandingApprovalTest < ColmenaTest
  def approval(tool: "linear.create_comment")
    StandingApproval.create!(package: packages(:support_triage), key: StandingApproval.key_for(tool), tool:, created_by: users(:operator))
  end

  test "unique per package and key" do
    approval
    assert_raises(ActiveRecord::RecordNotUnique) { approval }
    assert_equal({"mcp:linear.create_comment:*" => true}, StandingApproval.approvals_for(packages(:support_triage).id))
  end

  test "only mcp keys" do
    record = StandingApproval.new(package: packages(:support_triage), key: "write:*", tool: "x", created_by: users(:operator))
    refute record.valid?
  end

  test "revoke deletes the row and audits the tool" do
    row = approval

    row.revoke!(by: users(:owner))

    assert_equal 0, StandingApproval.count
    event = AuditEvent.last
    assert_equal ["standing_approval.revoked", {"tool" => "linear.create_comment"}, :note], [event.action, event.data, event.state]
    assert_equal "Ana Owner dejó de aprobar siempre linear.create_comment en support-triage", event.sentence
  end
end
