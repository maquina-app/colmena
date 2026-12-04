class AddTotpSecretToSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :totp_secret, :string
  end
end
