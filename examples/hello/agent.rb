require "nexo"

# The model loop: which model, what it is told, which tools it may use.
# Add a tool with `nexo-pack generate tool NAME --capability read`.
class HelloAgent < Nexo::Agent
  model ENV.fetch("NEXO_MODEL", nil) # nil: the model bound in Colmena
  instructions "You help with hello. Answer in one short paragraph."
end

# The entry point Colmena runs: one finite job per trigger.
class Hello < Nexo::Workflow
  agent HelloAgent

  def call(payload)
    reply = run_agent("Handle this request: #{payload[:text]}")
    {reply: reply.content}
  end
end
