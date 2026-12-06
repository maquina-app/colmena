class CreateRunEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :run_events do |t|
      t.references :run, null: false, foreign_key: true, index: false
      t.string :kind, null: false
      t.text :payload
      t.datetime :occurred_at, null: false
      t.datetime :created_at, null: false
      t.index [:run_id, :id]
    end
  end
end
