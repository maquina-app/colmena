# frozen_string_literal: true

require "test_helper"

class InvitationRouteTest < RouteTest
  ACCEPT = {"name" => "Pía", "password" => "another-long-password", "locale" => "en", "time_zone" => "Europe/Madrid"}.freeze

  test "accepting creates user with role" do
    post "/invitations/#{PENDING_INVITATION_TOKEN}", ACCEPT, SAME_ORIGIN

    assert_equal "/two_factor/new", URI(last_response.location).path
    user = User.find_by!(email_address: "pia@example.com")
    assert user.operator?
    assert_equal ["en", "Europe/Madrid"], [user.locale, user.time_zone]
    assert_equal user, invitations(:pending).accepted_user
    refute Session.last.verified?
  end

  test "the acceptance page in es and en, and 422 on a short password" do
    get "/invitations/#{PENDING_INVITATION_TOKEN}"
    assert_includes last_response.body, "Únete a Equipo Maquina"
    assert_includes last_response.body, "pia@example.com"

    assert_includes last_response.body, "Ana Owner te invitó con el rol operación."
    assert_includes last_response.body, "Decide en la Bandeja, ejecuta, reintenta y cancela."
    assert_includes last_response.body, %(data-controller="time-zone" data-time-zone-guess-value="true")
    assert_includes last_response.body, %(<option value="America/Mexico_City" selected>America/Mexico City · UTC−06:00</option>)

    get "/invitations/#{PENDING_INVITATION_TOKEN}", {}, "HTTP_ACCEPT_LANGUAGE" => "en"
    assert_includes last_response.body, "Join Equipo Maquina"
    assert_includes last_response.body, %(<option value="en" selected>), "the language the page speaks"

    post "/invitations/#{PENDING_INVITATION_TOKEN}", ACCEPT.merge("password" => "short"), SAME_ORIGIN
    assert_equal 422, last_response.status
    assert_includes last_response.body, %(aria-invalid="true")
    assert_includes last_response.body, %(data-time-zone-guess-value="false"), "a 422 keeps the chosen zone"
    refute User.exists?(email_address: "pia@example.com")
  end

  test "in production over plain HTTP the link stays unused" do
    post "/invitations/#{PENDING_INVITATION_TOKEN}", ACCEPT, SAME_ORIGIN.merge("colmena.production" => true, "HTTP_ACCEPT_LANGUAGE" => "en")

    assert_equal 422, last_response.status
    assert_includes last_response.body, "Colmena must be served over HTTPS."
    refute User.exists?(email_address: "pia@example.com")
    assert_nil invitations(:pending).reload.accepted_user
  end

  test "an invitation from a removed member still works without naming them" do
    invitation = invitations(:pending)
    invitation.invited_by.update_columns(name: nil, deactivated_at: Time.current)
    get "/invitations/#{ColmenaTest::PENDING_INVITATION_TOKEN}"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "Te invitaron con el rol"
  end

  test "an expired token gives 404" do
    travel 73.hours
    get "/invitations/#{PENDING_INVITATION_TOKEN}"

    assert_equal 404, last_response.status
    assert_includes last_response.body, "Este enlace ya no sirve."
    assert_includes last_response.body, "dura 72 horas"
    assert_includes last_response.body, %(<a href="/session/new">)

    post "/invitations/col_inv_NotARealInvitationTokenX", ACCEPT, SAME_ORIGIN
    assert_equal 404, last_response.status
    assert_includes last_response.body, "Este enlace ya no sirve."
  end

  test "the invitation token is not in the request log" do
    io = StringIO.new
    stack = Rack::Builder.new do
      use Colmena::RequestLog, log: Colmena::Log.new(io)
      run RouteTest::APP
    end
    Rack::MockRequest.new(stack).get("/invitations/#{PENDING_INVITATION_TOKEN}", "HTTP_HOST" => "example.org")

    assert_includes io.string, "path=/invitations/[TOKEN]"
    refute_includes io.string, PENDING_INVITATION_TOKEN
  end
end
