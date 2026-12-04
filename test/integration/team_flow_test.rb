# frozen_string_literal: true

require "test_helper"

# The whole first-run path on a fresh instance: claim it, enrol TOTP, invite an operator,
# who accepts, enrols, signs out and back in, and is kept out of the People tab.
class TeamFlowTest < RouteTest
  SETUP_TOKEN = "cst_TeamFlowSetupTokenForTheSuite"

  def setup
    [AuditEvent, ProviderConfig, McpServer, Secret, RecoveryCode, ApiToken, Session, Invitation, User, Setting].each(&:delete_all)
    @token_was = ENV["COLMENA_SETUP_TOKEN"]
    ENV["COLMENA_SETUP_TOKEN"] = SETUP_TOKEN
  end

  def teardown
    ENV["COLMENA_SETUP_TOKEN"] = @token_was
  end

  test "owner invites operator end to end" do
    post "/setup", {"token" => SETUP_TOKEN, "team_name" => "Ruta Norte", "name" => "Itzel Moreno",
                    "email_address" => "itzel@example.com", "password" => PASSWORD, "locale" => "es",
                    "time_zone" => "America/Mexico_City"}, SAME_ORIGIN
    enrol User.find_by!(email_address: "itzel@example.com")

    post "/invitations", {"email_address" => "olga@example.com", "role" => "operator"}, SAME_ORIGIN
    follow_redirect!
    assert_equal 200, last_response.status
    link = last_response.body[%r{/invitations/col_inv_\w+}]
    assert link, "the invitation link is shown once on /team"

    delete "/session", {}, SAME_ORIGIN
    clear_cookies

    post link, {"name" => "Olga Ruiz", "password" => PASSWORD, "locale" => "es", "time_zone" => "America/Mexico_City"}, SAME_ORIGIN
    assert_equal "/two_factor/new", URI(last_response.location).path
    operator = User.find_by!(email_address: "olga@example.com")
    assert operator.operator?
    enrol operator

    delete "/session", {}, SAME_ORIGIN
    assert_equal "/session/new", URI(last_response.location).path
    sign_in_as operator.reload

    get "/"
    assert_equal 200, last_response.status
    get "/team"
    assert_equal 403, last_response.status

    get "/team/audit"
    assert_equal 200, last_response.status
    assert_equal %w[invitation.accepted invitation.created], AuditEvent.where(action: %w[invitation.created invitation.accepted]).order(id: :desc).pluck(:action)
    assert_includes last_response.body, "Olga Ruiz"
  end

  private

  # GET the enrolment page (which generates this browser's secret), then confirm with the code
  # for the key it shows.
  def enrol(user)
    get "/two_factor/new"
    assert_equal 200, last_response.status
    secret = last_response.body[/value="([A-Z2-7]{32})"/, 1]
    post "/two_factor", {"code" => ROTP::TOTP.new(secret).now}, SAME_ORIGIN
    assert_equal "/two_factor/recovery_codes", URI(last_response.location).path
    assert user.reload.totp_enabled_at
  end
end
