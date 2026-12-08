require "time"

# A read tool: what changed in a public GitHub repository since a time. It runs without asking
# anyone and reaches only api.github.com (capabilities.fetch). No token: GitHub allows 60
# unauthenticated requests an hour per IP, and each call makes two.
class RepoActivity < Colmena::Tool
  REPO = %r{\A[A-Za-z0-9_.-]{1,39}/[A-Za-z0-9_.-]{1,100}\z}
  LIMIT = 30
  HEADERS = {"accept" => "application/vnd.github+json", "user-agent" => "colmena-daily-digest"}.freeze

  description "List the commits and the issues and pull requests of a public GitHub repository " \
    "created or updated since a time."
  parameter :repo, type: :string, description: "owner/name, for example rails/rails"
  parameter :since, type: :string, description: "ISO 8601 time, for example 2026-12-07T09:00:00Z"

  def execute(repo:, since:)
    return "Not a repository name: use owner/name." unless repo.match?(REPO) && (repo.split("/") & %w[. ..]).empty?

    since = Time.iso8601(since).utc.iso8601
    github = ctx.http("api.github.com")
    commits = github.get("/repos/#{repo}/commits", params: {since:, per_page: LIMIT}, headers: HEADERS)
    issues = github.get("/repos/#{repo}/issues", params: {since:, state: "all", per_page: LIMIT}, headers: HEADERS)
    return "Couldn't read #{repo} from GitHub: #{commits.error || issues.error}." unless commits.ok? && issues.ok?

    report(repo, since, Array(commits.json), Array(issues.json))
  rescue ArgumentError
    "Not an ISO 8601 time: #{since}"
  end

  private

  def report(repo, since, commits, issues)
    lines = ["#{repo} since #{since}: #{commits.size} commits, #{issues.size} issues and pull requests" \
      "#{" (first #{LIMIT} of each)" if [commits, issues].any? { it.size == LIMIT }}."]
    commits.each do |commit|
      message = commit.dig("commit", "message").to_s.lines.first.to_s.strip
      lines << "- commit #{commit["sha"].to_s[0, 7]} by #{commit.dig("commit", "author", "name")}: #{message}"
    end
    issues.each do |issue|
      kind = issue.key?("pull_request") ? "pull request" : "issue"
      lines << "- #{kind} ##{issue["number"]} (#{issue["state"]}) by #{issue.dig("user", "login")}: #{issue["title"]}"
    end
    lines.join("\n")
  end
end
