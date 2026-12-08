require "nexo"
require "time"

# The model loop: no tools, only the bound model.
class DailyDigestAgent < Nexo::Agent
  model ENV.fetch("NEXO_MODEL", nil) # nil: the model bound in Colmena
  instructions "You write a team's daily digest: one short paragraph, plain text."
end

# One digest per run. Colmena.memory keeps last_seen_at between runs: it is saved only when
# the run finishes done, so a failed run leaves the next one starting from the same point.
class DailyDigest < Nexo::Workflow
  agent DailyDigestAgent

  def call(_payload)
    memory = Colmena.memory
    since = memory.get("last_seen_at")
    now = Time.now.utc.iso8601
    span = since ? "from #{since} to #{now}" : "up to #{now} (the first digest)"
    reply = run_agent("Write a one-paragraph note for the period #{span}.")
    memory.put("last_seen_at", now)
    {since:, until: now, digest: reply.content}
  end
end
