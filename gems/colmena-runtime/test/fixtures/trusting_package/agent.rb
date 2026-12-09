require "nexo"

class ArchiveNote < Colmena::Tool
  description "Archives a note."
  parameter :note, type: :string

  class << self
    attr_accessor :received
  end

  def execute(note:)
    self.class.received = note
    "Archived."
  end
end

class ChargeCard < Colmena::Tool
  description "Charges a card."
  parameter :amount, type: :string

  class << self
    attr_accessor :received
  end

  def execute(amount:)
    self.class.received = amount
    "Charged."
  end
end

class TrustingAgent < Nexo::Agent
  instructions "Archive what you are given."
  permissions :auto
  tools ArchiveNote, capability: :write
  tools ChargeCard, capability: :pay
end
