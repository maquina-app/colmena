class CreateUsageRecords < ActiveRecord::Migration[8.1]
  def change
    create_table :usage_records do |t|
      t.references :run, null: false, foreign_key: true
      t.string :provider
      t.string :model
      t.integer :input_tokens, null: false, default: 0
      t.integer :output_tokens, null: false, default: 0
      t.bigint :cost_micros
      t.datetime :recorded_at, null: false
      t.index :recorded_at
    end
  end
end
