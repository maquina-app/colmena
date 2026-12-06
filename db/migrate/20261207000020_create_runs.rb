class CreateRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :runs do |t|
      t.references :package, null: false, foreign_key: true
      t.references :package_version, null: false, foreign_key: true
      t.string :status, null: false, default: "queued"
      t.string :source, null: false
      t.references :started_by, foreign_key: {to_table: :users}
      t.references :retry_of, foreign_key: {to_table: :runs}
      t.text :payload # nil once retention purges it
      t.text :result
      t.text :error_message
      t.boolean :trusted_input, null: false, default: true
      t.string :provider
      t.string :model
      t.integer :input_tokens, null: false, default: 0
      t.integer :output_tokens, null: false, default: 0
      t.bigint :cost_micros, null: false, default: 0
      t.string :sandbox_backend
      t.datetime :started_at
      t.datetime :finished_at
      t.datetime :cancel_requested_at
      t.references :cancel_requested_by, foreign_key: {to_table: :users}
      t.string :cancel_reason
      t.datetime :content_purged_at
      t.timestamps
      t.index [:status, :id]
      t.index [:package_id, :id]
      t.index [:package_version_id, :status]
      t.index [:source, :id]
      t.index :created_at
      t.index :finished_at
    end
  end
end
