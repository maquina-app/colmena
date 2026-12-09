# Wrong current passwords on /account, counted per session: the fifth ends that session
# (User#change_password!), so a hijacked cookie can't keep guessing. Kept apart from
# users.failed_sign_in_attempts, which a person's own typo shouldn't raise.
class AddPasswordChangeFailuresToSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :password_change_failures, :integer, default: 0, null: false
  end
end
