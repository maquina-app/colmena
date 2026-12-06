require "nexo"

class ReplyToTicket < Colmena::Tool
  description "Replies to a customer on a ticket."
  parameter :ticket_id, type: :integer
  parameter :body, type: :string

  class << self
    attr_accessor :received
  end

  def execute(ticket_id:, body:)
    self.class.received = body
    "Replied on ticket #{ticket_id}."
  end
end

class HoldingAgent < Nexo::Agent
  instructions "Reply to the customer."
  permissions :approve
  tools ReplyToTicket, capability: :write
  mcp :crm, **Colmena.mcp(:crm)
end
