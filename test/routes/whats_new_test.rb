# frozen_string_literal: true

require "test_helper"

class WhatsNewRouteTest < RouteTest
  test "every signed-in role reads it, in es and en, with this copy's version" do
    %i[owner maintainer operator viewer].each do |role|
      sign_in_as users(role)
      {"es" => ["Novedades", "25 de diciembre de 2026", "Versión 0.1.0"],
       "en" => ["What&#39;s new", "December 25, 2026", "Version 0.1.0"]}.each do |locale, (title, date, version)|
        users(role).update_column(:locale, locale)
        get "/whats_new"

        assert_equal 200, last_response.status, "#{role} in #{locale}"
        assert_includes last_response.body, "<h1>#{title}</h1>"
        assert_includes last_response.body, %(<time datetime="2026-12-25">#{date}</time> · #{version})
        assert_includes last_response.body, Colmena.version_label
        refute_match(/translation missing/i, last_response.body)
      end
    end
  end

  test "signed out goes to sign in" do
    get "/whats_new"

    assert_equal "/session/new", URI(last_response.location).path
  end

  test "the newest release is the version that is running, and the list is newest first" do
    releases = Colmena::WhatsNew::RELEASES

    assert_equal Colmena::VERSION, releases.first.version, "raise VERSION and add its release together"
    assert_equal releases.map(&:date).sort.reverse, releases.map(&:date)
  end

  test "every text belongs to exactly one release, in both languages" do
    listed = Colmena::WhatsNew::RELEASES.flat_map(&:items)
    assert_equal listed.uniq, listed

    %i[es en].each do |locale|
      texts = I18n.t("whats_new.items", locale:)
      assert_equal listed.sort, texts.keys.sort, locale.to_s
      texts.each { |key, text| assert_equal %i[body title], text.keys.sort, "#{locale} #{key}" }
    end
  end
end
