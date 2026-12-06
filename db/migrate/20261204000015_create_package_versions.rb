class CreatePackageVersions < ActiveRecord::Migration[8.1]
  def change
    create_table :package_versions do |t|
      t.references :package, foreign_key: true, index: false
      t.string :version
      t.string :digest, null: false, index: {unique: true}
      t.integer :byte_size, null: false
      t.string :status, null: false, default: "uploaded", index: true
      t.json :manifest
      t.json :reflection
      t.json :step_states, null: false, default: {}
      t.references :uploaded_by, null: false, foreign_key: {to_table: :users}
      t.datetime :checked_at
      t.datetime :activated_at
      t.timestamps
    end
    add_index :package_versions, [:package_id, :version], unique: true

    # The version that runs. A version's status is only its intake verdict.
    add_reference :packages, :active_version, foreign_key: {to_table: :package_versions}
  end
end
