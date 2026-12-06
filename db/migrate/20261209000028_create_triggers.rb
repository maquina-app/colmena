class CreateTriggers < ActiveRecord::Migration[8.1]
  def change
    create_table :triggers do |t|
      t.references :package, null: false, foreign_key: true
      t.string :name, null: false
      t.string :kind, null: false
      t.string :cron
      t.string :time_zone
      t.text :input
      t.string :overlap, null: false, default: "skip"
      t.datetime :next_fire_at
      t.datetime :last_fired_at
      t.string :verifier
      t.string :slug
      t.references :secret, foreign_key: true
      t.boolean :trusted_input, null: false, default: false
      t.integer :consecutive_failures, null: false, default: 0
      t.datetime :paused_at
      t.references :paused_by, foreign_key: {to_table: :users}
      t.references :created_by, null: false, foreign_key: {to_table: :users}
      t.timestamps
      t.index :name, unique: true
      t.index :slug, unique: true
      t.index [:kind, :next_fire_at]
    end
  end
end
