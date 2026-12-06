class CreateRunMessages < ActiveRecord::Migration[8.1]
  def change
    create_table :run_messages do |t|
      t.references :run, null: false, foreign_key: true, index: false
      t.integer :position, null: false
      t.string :role, null: false
      t.text :content
      t.string :tool_name
      t.datetime :created_at, null: false
      t.index [:run_id, :position], unique: true
    end
  end
end
