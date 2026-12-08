# One live password-reset link per user (the owner's, the forgot email's or the CLI's): only the
# token's HMAC digest, its expiry and the claim column (memory #4561, rule 18). Pruned hourly.
class CreatePasswordResets < ActiveRecord::Migration[8.1]
  def change
    create_table :password_resets do |t|
      t.references :user, null: false, foreign_key: true, index: {unique: true}
      t.string :token_digest, null: false, index: {unique: true}
      t.datetime :expires_at, null: false, index: true
      t.datetime :claimed_at
      t.timestamps
    end
  end
end
