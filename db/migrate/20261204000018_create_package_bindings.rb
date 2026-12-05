class CreatePackageBindings < ActiveRecord::Migration[8.1]
  def change
    create_table :package_bindings do |t|
      t.references :package_version, null: false, foreign_key: true, index: false
      t.string :kind, null: false
      t.string :requirement, null: false
      t.references :target, polymorphic: true, null: false
      t.string :model
      t.references :bound_by, null: false, foreign_key: {to_table: :users}
      t.timestamps
    end
    add_index :package_bindings, [:package_version_id, :kind, :requirement], unique: true, name: "index_package_bindings_on_requirement"
  end
end
