class CreateSecrets < ActiveRecord::Migration[8.1]
  def change
    create_table :secrets do |t|
      t.string :name, null: false
      t.string :scope, null: false
      t.text :value, null: false
      t.string :last_four
      t.references :set_by, null: false, foreign_key: {to_table: :users}
      t.datetime :set_at, null: false
      t.datetime :last_used_at
      t.timestamps
      t.index [:scope, :name], unique: true
    end
  end
end
