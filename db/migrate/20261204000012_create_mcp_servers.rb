class CreateMcpServers < ActiveRecord::Migration[8.1]
  def change
    create_table :mcp_servers do |t|
      t.string :name, null: false, index: {unique: true}
      t.string :transport, null: false
      t.string :url
      t.text :command
      t.string :auth_kind, null: false, default: "none"
      t.references :secret, foreign_key: true
      t.references :created_by, null: false, foreign_key: {to_table: :users}
      t.datetime :approved_stdio_at
      t.references :approved_stdio_by, foreign_key: {to_table: :users}
      t.timestamps
    end
  end
end
