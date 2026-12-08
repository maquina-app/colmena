require_relative "../test_helper"

class RepoActivityTest < Minitest::Test
  COMMITS = [{"sha" => "a1b2c3d4e5", "commit" => {"message" => "Fix the cache key\n\nLonger body", "author" => {"name" => "Ana"}}}].freeze
  ISSUES = [
    {"number" => 12, "state" => "open", "title" => "Slow boot", "user" => {"login" => "luis"}},
    {"number" => 13, "state" => "closed", "title" => "Faster boot", "user" => {"login" => "ana"}, "pull_request" => {}}
  ].freeze

  def test_lists_commits_issues_and_pull_requests_since_a_time
    Colmena::Tool.http = FakeHttp.new("/repos/rails/rails/commits" => COMMITS, "/repos/rails/rails/issues" => ISSUES)

    report = RepoActivity.new.execute(repo: "rails/rails", since: "2026-12-07T09:00:00-06:00")

    assert_equal <<~TEXT.chomp, report
      rails/rails since 2026-12-07T15:00:00Z: 1 commits, 2 issues and pull requests.
      - commit a1b2c3d by Ana: Fix the cache key
      - issue #12 (open) by luis: Slow boot
      - pull request #13 (closed) by ana: Faster boot
    TEXT
    hosts_and_params = Colmena::Tool.http.requests.map { [it[0], it[2][:since]] }
    assert_equal [["api.github.com", "2026-12-07T15:00:00Z"]] * 2, hosts_and_params
  end

  def test_reports_a_failed_request
    Colmena::Tool.http = FakeHttp.new("/repos/rails/rails/commits" => "request failed (Net::ReadTimeout)", "/repos/rails/rails/issues" => [])

    assert_equal "Couldn't read rails/rails from GitHub: request failed (Net::ReadTimeout).",
      RepoActivity.new.execute(repo: "rails/rails", since: "2026-12-07T09:00:00Z")
  end

  def test_refuses_a_bad_repository_or_time_without_a_request
    Colmena::Tool.http = FakeHttp.new({})

    assert_equal "Not a repository name: use owner/name.", RepoActivity.new.execute(repo: "../etc", since: "2026-12-07T09:00:00Z")
    assert_equal "Not an ISO 8601 time: yesterday", RepoActivity.new.execute(repo: "rails/rails", since: "yesterday")
    assert_empty Colmena::Tool.http.requests
  end
end
