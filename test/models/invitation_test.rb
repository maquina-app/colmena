# frozen_string_literal: true

require "test_helper"

class InvitationTest < ColmenaTest
  test "expires after 72 hours" do
    invitation = Invitation.invite(email_address: "luz@example.com", role: "viewer", by: users(:owner))

    assert invitation.persisted?
    assert_equal invitation, Invitation.find_usable(invitation.token)
    travel 73.hours
    assert_nil Invitation.find_usable(invitation.token)
  end

  test "accept creates a user with the role" do
    invitation = Invitation.find_usable(PENDING_INVITATION_TOKEN)
    user = invitation.accept!(name: "Pía", password: PASSWORD, locale: "en", time_zone: "Europe/Madrid")

    assert user.persisted?
    assert user.operator?
    assert_equal "pia@example.com", user.email_address
    assert_equal user, invitation.reload.accepted_user
    assert_nil Invitation.find_usable(PENDING_INVITATION_TOKEN)
    assert_equal [user, "invitation.accepted"], [AuditEvent.last.actor, AuditEvent.last.action]
  end

  test "can't invite someone on the team or already invited" do
    on_team = Invitation.invite(email_address: "Mario@example.com", role: "viewer", by: users(:owner))
    invited = Invitation.invite(email_address: "pia@example.com", role: "viewer", by: users(:owner))

    assert_equal ["Esa persona ya está en el equipo."], on_team.errors[:email_address]
    assert_equal ["Ya hay una invitación pendiente para ese correo: revócala en la lista para crear otra."], invited.errors[:email_address]
  end

  test "a revoked invitation no longer works" do
    invitations(:pending).revoke!(by: users(:owner))

    assert_nil Invitation.find_usable(PENDING_INVITATION_TOKEN)
    assert_equal "invitation.revoked", AuditEvent.last.action
  end
end
