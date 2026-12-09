# A second person can decline a version waiting for approval, with an optional reason: it can't be
# activated after that. Plain columns (no foreign key): adding one rebuilds the table in SQLite.
class AddDeclineToPackageVersions < ActiveRecord::Migration[8.1]
  def change
    add_column :package_versions, :declined_at, :datetime
    add_column :package_versions, :declined_by_id, :integer
    add_column :package_versions, :decline_reason, :text
    add_index :package_versions, :declined_by_id
  end
end
