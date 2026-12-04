class CreateInvitations < ActiveRecord::Migration[8.1]
  def change
    create_table :invitations do |t|
      t.string :email_address, null: false, index: true
      t.string :role, null: false
      t.string :token_digest, null: false, index: {unique: true}
      t.references :invited_by, null: false, foreign_key: {to_table: :users}
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.references :accepted_user, foreign_key: {to_table: :users}
      t.datetime :revoked_at
      t.timestamps
    end
  end
end
