class CreateDeliveries < ActiveRecord::Migration[8.1]
  def change
    create_table :deliveries do |t|
      t.references :trigger, null: false, index: false, foreign_key: {on_delete: :cascade}
      t.string :delivery_id
      t.string :status, null: false
      t.references :run, foreign_key: {on_delete: :nullify}
      t.datetime :received_at, null: false
      t.index [:trigger_id, :id]
      t.index [:trigger_id, :delivery_id], unique: true
      t.index :received_at
    end
  end
end
