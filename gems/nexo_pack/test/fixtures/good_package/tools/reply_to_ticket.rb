require "erb"

class ReplyToTicket < Colmena::Tool
  description "Replies to the customer on a ticket."
  parameter :ticket, type: :string
  parameter :body, type: :string

  TEMPLATE = File.read(File.join(__dir__, "templates/reply.text.erb"))

  def execute(ticket:, body:)
    text = ERB.new(TEMPLATE).result_with_hash(ticket:, body:)
    res = ctx.http("status.linear.app").post("/tickets/#{ticket}/replies", json: {text:})
    res.ok? ? "Replied on #{ticket}." : {error: res.error}
  end
end
