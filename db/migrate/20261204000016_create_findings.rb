class CreateFindings < ActiveRecord::Migration[8.1]
  def change
    create_table :findings do |t|
      t.references :package_version, null: false, foreign_key: true
      t.string :stage, null: false
      t.string :category, null: false
      t.string :severity, null: false
      t.string :path, null: false
      t.integer :line
      t.text :message, null: false
      t.json :data, null: false, default: {}
      t.timestamps
    end
  end
end
