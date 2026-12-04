class CreateAuditEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :audit_events do |t|
      t.references :actor, foreign_key: {to_table: :users}
      t.string :action, null: false
      t.references :subject, polymorphic: true, index: true
      t.json :data, null: false, default: {}
      t.datetime :created_at, null: false, index: true
    end
  end
end
