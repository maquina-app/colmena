# frozen_string_literal: true

require "test_helper"

class DeliveryTest < ColmenaTest
  def hook = triggers(:linear_issues)

  test "prune keeps a week of rejections, a month of accepted and each trigger's newest accepted" do
    now = Time.current
    old_rejected = hook.deliveries.create!(status: "bad_signature", received_at: now - 8.days)
    recent_rejected = hook.deliveries.create!(status: "duplicate", received_at: now - 6.days)
    old_accepted = hook.deliveries.create!(status: "accepted", delivery_id: "a", received_at: now - 40.days)
    newest_old_accepted = hook.deliveries.create!(status: "accepted", delivery_id: "b", received_at: now - 31.days)

    assert_equal 2, Delivery.prune!(now:)
    assert_equal [recent_rejected, newest_old_accepted].map(&:id).sort, Delivery.pluck(:id).sort
    refute Delivery.exists?(old_rejected.id)
    refute Delivery.exists?(old_accepted.id)
  end

  test "sender ids" do
    assert Delivery.valid_sender_id?("evt_1", required: true)
    refute Delivery.valid_sender_id?(nil, required: true)
    assert Delivery.valid_sender_id?(nil, required: false)
    refute Delivery.valid_sender_id?("a b", required: false)
    refute Delivery.valid_sender_id?("x" * 256, required: true)
    refute Delivery.valid_sender_id?(7, required: true)
  end
end
