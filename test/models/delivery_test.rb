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

  test "releasing a body digest frees only rows received before the cutoff, so the unique index still stops a race inside the window" do
    now = Time.current
    old = hook.deliveries.create!(status: "accepted", signature_digest: "old", received_at: now - 11.minutes)
    recent = hook.deliveries.create!(status: "accepted", signature_digest: "recent", received_at: now - 1.minute)

    hook.deliveries.release_digest("old", before: now - 10.minutes)
    hook.deliveries.release_digest("recent", before: now - 10.minutes)

    assert_nil old.reload.signature_digest
    assert_equal "recent", recent.reload.signature_digest
    assert_raises(ActiveRecord::RecordNotUnique) do
      hook.deliveries.create!(status: "accepted", signature_digest: "recent", received_at: now)
    end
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
