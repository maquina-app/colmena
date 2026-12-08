# "Send outputs to": a trigger's optional delivery URL (encrypted, shown only as its hint) and
# the delivery secret that signs each POST, plus one output_deliveries row per done run of a
# trigger with a URL. Runtime::OutputSender sends the rows (up to 3 attempts); delivery_id is
# the X-Colmena-Delivery header, the same on every attempt.
class CreateOutputDeliveries < ActiveRecord::Migration[8.1]
  def change
    add_column :triggers, :delivery_url, :text
    add_column :triggers, :delivery_url_hint, :string
    add_column :triggers, :delivery_secret_id, :integer
    add_column :triggers, :consecutive_delivery_failures, :integer, default: 0, null: false
    add_index :triggers, :delivery_secret_id
    add_foreign_key :triggers, :secrets, column: :delivery_secret_id

    create_table :output_deliveries do |t|
      t.integer :run_id, null: false
      t.integer :trigger_id
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :next_attempt_at
      t.string :last_status
      t.string :delivery_id, null: false
      t.datetime :delivered_at
      t.timestamps
    end
    add_index :output_deliveries, :run_id, unique: true
    add_index :output_deliveries, :delivery_id, unique: true
    add_index :output_deliveries, [:status, :next_attempt_at]
    add_foreign_key :output_deliveries, :runs, on_delete: :cascade
    add_foreign_key :output_deliveries, :triggers, on_delete: :nullify
  end
end
