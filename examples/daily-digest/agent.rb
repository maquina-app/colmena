require "nexo"
require "time"
require_relative "tools/repo_activity"

# Reads a repository's recent activity and writes the note: one read tool, nothing that writes.
class DailyDigestAgent < Nexo::Agent
  model ENV.fetch("NEXO_MODEL", nil) # nil: the model bound in Colmena
  instructions <<~TEXT
    You write a team's daily digest of a GitHub repository. Call repo_activity exactly once
    with the repository and time you are given, then write one short paragraph in plain text:
    what moved forward, what was opened or closed, and who was most active. Use only what
    repo_activity returned; if it returned nothing, say it was a quiet period. If it returned
    an error, say the digest couldn't be written and why.
  TEXT
  tools RepoActivity, capability: :read
end

# One digest per run. Colmena.memory keeps, per repository, when the last finished run ended:
# it is saved only when the run finishes done, so a failed run leaves the next one starting
# from the same point. The first run covers the last 24 hours.
class DailyDigest < Nexo::Workflow
  agent DailyDigestAgent

  FIRST_SPAN = 24 * 60 * 60

  def call(payload)
    repo = payload[:repo].to_s
    memory = Colmena.memory
    key = "since.#{repo.downcase.tr("/", ".")}"[0, 64]
    now = Time.now.utc
    since = memory.get(key) || (now - FIRST_SPAN).iso8601
    reply = run_agent("Repository: #{repo}\nSince: #{since}\nUntil: #{now.iso8601}")
    memory.put(key, now.iso8601)
    {repo:, since:, until: now.iso8601, digest: reply.content}
  end
end
