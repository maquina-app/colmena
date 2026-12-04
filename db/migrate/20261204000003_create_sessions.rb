class CreateSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :sessions do |t|
      t.references :user, null: false, foreign_key: true
      t.string :token_digest, null: false, index: {unique: true}
      t.string :ip
      t.string :user_agent
      t.datetime :verified_at
      t.integer :second_factor_attempts, null: false, default: 0
      t.datetime :last_seen_at, null: false
      t.timestamps
    end
  end
end
