# frozen_string_literal: true

require "test_helper"

class RecoveryCodeTest < ColmenaTest
  test "a code is claimed once, whatever its spelling" do
    user = users(:operator)
    code = RecoveryCode.generate_for!(user).first

    assert_same true, RecoveryCode.redeem(user, code.delete("-").upcase)
    assert_same false, RecoveryCode.redeem(user, code)
    assert_same false, RecoveryCode.redeem(user, "not-a-code")
    assert_equal 9, user.recovery_codes.unused.count
  end

  test "another person's code does not work" do
    code = RecoveryCode.generate_for!(users(:operator)).first

    assert_same false, RecoveryCode.redeem(users(:viewer), code)
  end
end
