# Files a run saves (Colmena.output in package code): one row per (run, name), the bytes
# encrypted in a binary column (a re-save replaces the row). Name, type and byte_size stay
# plaintext so the unique index and the limits (10 files, 10 MiB per run) are decided in SQL and
# lists never decrypt. Rows go with the run (cascade) and with its content under retention.
class CreateRunOutputs < ActiveRecord::Migration[8.1]
  def change
    create_table :run_outputs do |t|
      t.integer :run_id, null: false
      t.string :name, null: false, limit: 80
      t.string :content_type, null: false
      t.integer :byte_size, null: false
      t.binary :content, null: false
      t.timestamps
    end
    add_index :run_outputs, [:run_id, :name], unique: true
    add_foreign_key :run_outputs, :runs, on_delete: :cascade
  end
end
