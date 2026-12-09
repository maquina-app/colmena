# frozen_string_literal: true

require "test_helper"

class TeamPageTest < RouteTest
  TABS = {"/team" => %w[Personas People], "/team/tokens" => ["Tokens de API", "API tokens"],
          "/team/audit" => %w[Bitácora Audit\ log], "/team/instance" => %w[Instancia Instance]}.freeze

  test "renders in es and en" do
    owner = users(:owner)
    sign_in_as owner
    ApiToken.issue(user: users(:maintainer), name: "deploy").revoke!(by: owner)
    users(:viewer).deactivate!(by: owner)

    {"es" => 0, "en" => 1}.each do |locale, index|
      owner.update_column(:locale, locale)
      TABS.each do |path, labels|
        get path

        assert_equal 200, last_response.status, "#{path} in #{locale}"
        assert_includes last_response.body, %(<html lang="#{locale}")
        assert_includes last_response.body, %(aria-current="page">#{labels[index]}</a>)
      end
    end
    assert_includes last_response.body, "COLMENA_KEY"
  end

  test "each role sees only its tabs and its team link" do
    {maintainer: ["/team/tokens", 2], viewer: ["/team/audit", 1]}.each do |name, (path, tabs)|
      sign_in_as users(name)
      get "/team/audit"

      assert_includes last_response.body, %(<a href="#{path}" aria-current="page">)
      assert_equal tabs, last_response.body[%r{<nav data-component="tabs" aria-label="[^"]+">.*?</nav>}m].scan("<a ").size
    end
  end
end
