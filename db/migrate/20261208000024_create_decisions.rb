class CreateDecisions < ActiveRecord::Migration[8.1]
  def change
    create_table :decisions do |t|
      t.references :run, null: false, foreign_key: true, index: false
      # The held event decided: unique, so a hold is decided once. No foreign key: retention
      # purges a finished run's events, and the decision stays as history.
      t.integer :run_event_id, null: false
      t.index :run_event_id, unique: true
      t.references :user, null: false, foreign_key: true
      t.string :kind, null: false
      t.string :tool, null: false
      t.text :reason
      t.text :answer
      t.datetime :decided_at, null: false
      t.datetime :created_at, null: false
      t.index [:run_id, :id]
      t.index :decided_at
    end
  end
end
