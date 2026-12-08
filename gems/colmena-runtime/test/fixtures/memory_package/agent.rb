require "nexo"

class RememberingAgent < Nexo::Agent
  instructions "Keep what the customer tells you."
  permissions :auto
  tools Colmena::Recall, Colmena::MemoryKeys, capability: :read
  tools Colmena::Remember, Colmena::Forget, capability: :write
end
