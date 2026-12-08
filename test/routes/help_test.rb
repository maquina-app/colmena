# frozen_string_literal: true

require "test_helper"

class HelpRouteTest < RouteTest
  GUIDE_TITLES = {"/help" => %(<h1 id="user-guide">User guide</h1>), "/help/webhooks" => %(<h1 id="webhooks">Webhooks</h1>)}.freeze

  test "the guides render in English for a signed-in reader in either locale" do
    viewer = users(:viewer)
    sign_in_as viewer

    {"es" => "Ayuda (en inglés)", "en" => "Help"}.each do |locale, label|
      viewer.update_column(:locale, locale)
      GUIDE_TITLES.each do |path, title|
        get path

        assert_equal 200, last_response.status, "#{path} in #{locale}"
        assert_includes last_response.body, %(<html lang="#{locale}")
        assert_includes last_response.body, %(<article data-component="prose" lang="en">)
        assert_includes last_response.body, title
        assert_includes last_response.body, %(<nav aria-label="Contents" data-help-part="toc">)
        assert_includes last_response.body, %(href="/help" data-component="button" data-variant="ghost" data-size="icon" aria-label="#{label}" title="#{label}")
      end
    end
  end

  test "links between the guides point at /help, and the other docs are text" do
    sign_in_as users(:viewer)

    get "/help"
    assert_includes last_response.body, %(<a href="/help/webhooks">Webhooks</a>)
    assert_includes last_response.body, %(<a href="#the-inbox">)
    assert_includes last_response.body, "<code>docs/deploy-guide.md</code>"
    refute_match(/href="[^"]*\.md/, last_response.body)

    get "/help/webhooks"
    assert_includes last_response.body, %(<a href="/help#webhooks">user guide</a>)
  end

  test "the top bar's help is marked current on a guide, and the phone menu has it" do
    sign_in_as users(:viewer)
    get "/help/webhooks"

    assert_match %r{<a href="/help" data-component="button"[^>]*aria-current="page"}, last_response.body
    assert_includes last_response.body, %(<a href="/help">Help</a>)
  end

  test "signed out goes to sign in" do
    %w[/help /help/webhooks].each do |path|
      get path

      assert_equal "/session/new", URI(last_response.location).path, path
    end
  end

  test "every context link points at a heading that exists" do
    ids = Colmena::Help::GUIDES.to_h { [it.path, it.html.scan(/<h\d id="([^"]+)"/).flatten] }

    HelpHelper::TOPICS.each do |topic, href|
      path, anchor = href.split("#", 2)

      assert ids.key?(path), "#{topic}: #{path} is not a guide"
      assert_includes ids.fetch(path), anchor, "#{topic}: #{href} has no heading" if anchor
    end
  end

  test "context links render on their screens in es and en" do
    owner = users(:owner)
    sign_in_as owner
    screens = {
      "/inbox" => :inbox,
      "/runs" => :runs,
      "/triggers" => :triggers,
      "/triggers/new" => :triggers,
      "/triggers/#{triggers(:linear_issues).id}/edit" => :webhooks,
      "/triggers/#{triggers(:daily_refunds).id}/edit" => :schedules,
      "/connections" => :providers,
      "/connections/mcp" => :secrets,
      "/connections/secrets" => :secrets,
      "/agents/support-triage/findings" => :findings
    }

    %w[es en].each do |locale|
      owner.update_column(:locale, locale)
      screens.each do |path, topic|
        get path

        assert_equal 200, last_response.status, path
        link = %(<a href="#{HelpHelper::TOPICS.fetch(topic)}" data-component="help-link">)
        assert_includes last_response.body, link, "#{path} in #{locale}"
        assert_includes last_response.body, "<span>#{CGI.escapeHTML(I18n.t("help.links.#{topic}", locale:))}</span>", "#{path} in #{locale}"
      end
    end
  end
end
