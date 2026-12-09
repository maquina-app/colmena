# How a reset link was handed out (owner, email or cli), so the "Forgot your password?" email
# can't replace a live link the owner or the CLI issued. Links issued before this have none.
class AddViaToPasswordResets < ActiveRecord::Migration[8.1]
  def change
    add_column :password_resets, :via, :string
  end
end
