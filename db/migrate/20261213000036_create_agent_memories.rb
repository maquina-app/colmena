# Package code's per-agent key-value store (Colmena.memory). The value is JSON, encrypted
# (non-deterministic); key and byte_size stay plaintext so the unique index and the limits
# (200 keys, 1 MiB summed byte_size per package) are decided in SQL. Rows are written only when a
# run finishes done (Run#finish!), and purged by updated_at when run_retention_days is set.
class CreateAgentMemories < ActiveRecord::Migration[8.1]
  def change
    create_table :agent_memories do |t|
      t.references :package, null: false, foreign_key: true
      t.string :key, null: false, limit: 64
      t.text :value, null: false
      t.integer :byte_size, null: false
      t.boolean :trusted, null: false, default: true
      t.references :written_by_run, foreign_key: {to_table: :runs, on_delete: :nullify}
      t.timestamps
    end
    add_index :agent_memories, [:package_id, :key], unique: true
    add_index :agent_memories, :updated_at
  end
end
