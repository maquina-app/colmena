class CreateMcpAuthorizations < ActiveRecord::Migration[8.1]
  def change
    create_table :mcp_authorizations do |t|
      t.references :mcp_server, null: false, foreign_key: {on_delete: :cascade}
      t.references :user, null: false, index: false, foreign_key: true
      t.references :session, null: false, foreign_key: {on_delete: :cascade}
      t.string :state_digest, null: false, index: {unique: true}
      t.text :secrets, null: false
      t.string :token_endpoint
      t.string :issuer
      t.string :resource
      t.datetime :expires_at, null: false
      t.datetime :consumed_at
      t.timestamps
    end
  end
end
