class CreateStandingApprovals < ActiveRecord::Migration[8.1]
  def change
    create_table :standing_approvals do |t|
      t.references :package, null: false, foreign_key: true, index: false
      t.string :key, null: false
      t.string :tool, null: false
      t.references :created_by, null: false, foreign_key: {to_table: :users}
      t.references :decision, foreign_key: true, index: false
      t.datetime :created_at, null: false
      t.index [:package_id, :key], unique: true
    end
  end
end
