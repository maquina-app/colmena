# frozen_string_literal: true

# A provider binding a maintainer carries to a new version is theirs (bound_by) and points at the
# owner's binding it copies. Rebinding that source clears the link, so the copy stops counting as
# owner-chosen until someone saves it again.
class AddCopiedFromToPackageBindings < ActiveRecord::Migration[8.1]
  def change
    add_reference :package_bindings, :copied_from, foreign_key: {to_table: :package_bindings, on_delete: :nullify}
  end
end
