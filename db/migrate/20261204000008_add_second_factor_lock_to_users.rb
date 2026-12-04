class AddSecondFactorLockToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :second_factor_failures, :integer, null: false, default: 0
    add_column :users, :second_factor_locked_until, :datetime
  end
end
