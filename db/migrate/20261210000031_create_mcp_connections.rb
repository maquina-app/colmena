class CreateMcpConnections < ActiveRecord::Migration[8.1]
  def change
    create_table :mcp_connections do |t|
      t.references :mcp_server, null: false, index: {unique: true}, foreign_key: {on_delete: :cascade}
      t.references :connected_by, null: false, foreign_key: {to_table: :users}
      t.text :credentials, null: false
      t.string :token_endpoint, null: false
      t.string :issuer
      t.string :resource, null: false
      t.datetime :access_expires_at
      t.datetime :refreshed_at
      t.datetime :expired_at
      t.datetime :connected_at, null: false
      t.timestamps
    end
  end
end
