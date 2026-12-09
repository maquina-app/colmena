# Everyone who uploaded a version's exact bytes besides its first uploader
# (PackageVersion#uploaders): uploading the same file again makes you an uploader too, so you
# can't be the second person who approves it.
class CreatePackageUploaders < ActiveRecord::Migration[8.1]
  def change
    create_table :package_uploaders do |t|
      t.references :package_version, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: true
      t.timestamps
    end
    add_index :package_uploaders, [:package_version_id, :user_id], unique: true
  end
end
