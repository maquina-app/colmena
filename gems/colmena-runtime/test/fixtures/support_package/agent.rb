require "nexo"

class LookupCustomer < Colmena::Tool
  description "Looks up a customer by email."
  parameter :email, type: :string

  class << self
    attr_accessor :received
  end

  def execute(email:)
    self.class.received = email
    "Customer #{email} is on the gold plan."
  end
end

class CustomerAgent < Nexo::Agent
  instructions "Help the customer."
  tools LookupCustomer, capability: :read
  mcp :crm, **Colmena.mcp(:crm)
  mcp_allow "find_contact"
  fetch_allow "api.example.mx"
end
