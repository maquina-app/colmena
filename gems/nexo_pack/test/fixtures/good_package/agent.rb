require "nexo"
require_relative "tools/search_tickets"
require_relative "tools/reply_to_ticket"
require_relative "tools/update_ticket_status"

class SupportTriageAgent < Nexo::Agent
  model ENV.fetch("NEXO_MODEL", nil)
  instructions "Triage the issue, find similar tickets and draft a reply. Never close tickets."
  tools SearchTickets, capability: :read
  tools ReplyToTicket, UpdateTicketStatus, capability: :write
  mcp :linear, **Colmena.mcp(:linear)
  mcp_allow "get_issue", "list_comments"
end

class SupportTriage < Nexo::Workflow
  agent SupportTriageAgent

  def call(payload)
    reply = run_agent("Triage Linear issue #{payload[:issue_id]}")
    {reply: reply.content}
  end
end
