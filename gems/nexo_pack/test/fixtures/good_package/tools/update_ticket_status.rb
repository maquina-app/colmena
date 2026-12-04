class UpdateTicketStatus < Colmena::Tool
  description "Moves a ticket to triaged or waiting. Never closes it."
  parameter :ticket, type: :string
  parameter :status, type: :string

  def execute(ticket:, status:)
    return {error: "closing is not allowed"} if status == "closed"

    res = ctx.http("status.linear.app").patch("/tickets/#{ticket}", json: {status:})
    res.ok? ? "#{ticket} is #{status}." : {error: res.error}
  end
end
