class AddForwardingToMcpAuthorizations < ActiveRecord::Migration[8.1]
  def change
    add_column :mcp_authorizations, :forwarded_at, :datetime
    add_column :mcp_authorizations, :sends_iss, :boolean, null: false, default: false
  end
end
