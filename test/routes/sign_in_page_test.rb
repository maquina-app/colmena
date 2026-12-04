# frozen_string_literal: true

require "test_helper"

class SignInPageTest < RouteTest
  test "shows totp step after password" do
    user = users(:viewer)
    post "/session", {"email_address" => user.email_address, "password" => PASSWORD}, SAME_ORIGIN
    assert_equal "/session/totp", URI(last_response.location).path

    get "/session/totp", {}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_includes last_response.body, "Enter your code"
    assert_equal 6, last_response.body.scan(%(autocomplete="one-time-code")).size
    assert_includes last_response.body, %(<input type="hidden" name="code" value="" data-otp-target="code">)
    assert_includes last_response.body, %(href="/session/totp?recovery=1")

    get "/session/totp", {"recovery" => "1"}, {"HTTP_ACCEPT_LANGUAGE" => "en"}
    assert_includes last_response.body, "Use a recovery code"
    assert_includes last_response.body, %(name="recovery_code")
    refute_includes last_response.body, "one-time-code"
  end

  test "renders in es and en" do
    {"es" => ["Entrar", "Usa el correo con el que te invitó tu equipo."],
     "en" => ["Sign in", "Use the email your team invited."]}.each do |locale, (title, lede)|
      get "/session/new", {}, {"HTTP_ACCEPT_LANGUAGE" => locale}

      assert_equal 200, last_response.status
      assert_includes last_response.body, %(<html lang="#{locale}")
      assert_includes last_response.body, "<h1>#{title}</h1>"
      assert_includes last_response.body, lede
      assert_includes last_response.body, %(autocomplete="current-password")
    end
  end
end
