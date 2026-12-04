# frozen_string_literal: true

require "test_helper"

class ApiTokenTest < ColmenaTest
  test "authenticates by digest" do
    assert_equal api_tokens(:ci_push), ApiToken.authenticate(CI_PUSH_TOKEN)
    assert api_tokens(:ci_push).last_used_at
    assert_nil ApiToken.authenticate(CI_PUSH_TOKEN.succ)
    assert_nil ApiToken.authenticate(nil)
  end

  test "the plaintext is never stored" do
    api_token = ApiToken.issue(user: users(:owner), name: "Deploy")
    raw = ActiveRecord::Base.lease_connection.select_one("SELECT * FROM api_tokens WHERE id = #{api_token.id}")

    assert_match(/\Acol_pat_\w{24}\z/, api_token.token)
    assert_equal api_token.token[0, 12], raw["token_hint"]
    refute(raw.values.any? { it.to_s.include?(api_token.token) })
    assert_equal api_token, ApiToken.authenticate(api_token.token)
  end

  test "a revoked token fails" do
    api_tokens(:ci_push).revoke!(by: users(:maintainer))

    assert_nil ApiToken.authenticate(CI_PUSH_TOKEN)
    assert_equal "api_token.revoked", AuditEvent.last.action
  end

  test "a maintainer manages only their own tokens" do
    owner_token = ApiToken.issue(user: users(:owner), name: "Owner's")

    assert Policy.can?(users(:maintainer), :manage_api_tokens, api_tokens(:ci_push))
    refute Policy.can?(users(:maintainer), :manage_api_tokens, owner_token)
    assert Policy.can?(users(:owner), :manage_api_tokens, api_tokens(:ci_push))
    refute Policy.can?(users(:operator), :manage_api_tokens)
  end
end
