class CreateRecoveryCodes < ActiveRecord::Migration[8.1]
  def change
    create_table :recovery_codes do |t|
      t.references :user, null: false, foreign_key: true
      t.string :code_digest, null: false, index: {unique: true}
      t.datetime :used_at
      t.datetime :created_at, null: false
    end
  end
end
