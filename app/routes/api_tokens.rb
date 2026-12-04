# frozen_string_literal: true

# /api_tokens: personal access tokens for /api/*. The plaintext is shown once on /team/tokens.
App.hash_branch("api_tokens") do |r|
  authorize! :manage_api_tokens

  # POST /api_tokens with name: a token for the signed-in person.
  r.post true do
    api_token = ApiToken.issue(user: current_user, name: r.params["name"].to_s)
    next team_tokens_page(api_token:, status: 422) unless api_token.persisted?

    flash["api_token"] = api_token.token
    flash["notice"] = t("team.notices.token_created", name: api_token.name)
    r.redirect "/team/tokens"
  end

  # DELETE /api_tokens/:id: the owner revokes any token, a maintainer only their own (403).
  r.delete Integer do |id|
    api_token = ApiToken.active.find_by(id:)
    next unless api_token

    authorize! :manage_api_tokens, api_token
    api_token.revoke!(by: current_user)
    flash["notice"] = t("team.notices.token_revoked", name: api_token.name)
    r.redirect "/team/tokens"
  end
end
