# frozen_string_literal: true

# "Approve always" for one MCP tool on one agent (package), stored as Nexo's remembered key
# "mcp:<tool>:*". Sent to the worker with every execute, so later runs of the agent never hold on
# that tool. Revoking affects only runs that start afterwards.
class StandingApproval < ActiveRecord::Base
  belongs_to :package
  belongs_to :created_by, class_name: "User"
  belongs_to :decision, optional: true

  # A tool name a key can hold, and the key itself: the worker seeds only keys of this shape.
  TOOL = /[^:\s]+/
  KEY = /\Amcp:#{TOOL}:\*\z/

  validates :key, format: {with: KEY}

  scope :oldest_first, -> { order(:created_at, :id) }

  def self.key_for(tool) = "mcp:#{tool}:*"

  # {"mcp:<tool>:*" => true, …} for the package's execute message.
  def self.approvals_for(package_id) = where(package_id:).pluck(:key).index_with(true)

  # From an approve_always decision, inside its transaction. An existing row is kept.
  def self.grant!(decision)
    package_id = decision.run.package_id
    key = key_for(decision.tool)
    find_by(package_id:, key:) || create!(package_id:, key:, tool: decision.tool, created_by: decision.user, decision:)
  end

  # DELETE /agents/:name/standing_approvals/:id.
  def revoke!(by:)
    transaction do
      destroy!
      AuditEvent.record!(actor: by, action: "standing_approval.revoked", subject: package, data: {tool:})
    end
  end
end
