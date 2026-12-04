class CreateUsers < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      t.string :email_address, null: false
      t.string :name
      t.string :role, null: false
      t.string :locale, null: false, default: "es"
      t.string :time_zone, null: false, default: "America/Mexico_City"
      t.string :password_digest, null: false
      t.string :totp_secret
      t.datetime :totp_enabled_at
      t.integer :totp_last_used_step
      t.integer :failed_sign_in_attempts, null: false, default: 0
      t.datetime :last_seen_at
      t.datetime :deactivated_at
      t.timestamps

      t.index :email_address, unique: true, where: "deactivated_at IS NULL"
      t.index :role, unique: true, where: "role = 'owner'", name: "index_users_on_role_owner"
    end
  end
end
