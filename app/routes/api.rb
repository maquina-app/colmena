# frozen_string_literal: true

# /api/*: authenticated in app/app.rb with Authorization: Bearer col_pat_… (authenticate_api!).
# Add endpoints with App.hash_branch(:api, "<segment>").

# GET /api/me: who the token acts as.
App.hash_branch(:api, "me") do |r|
  r.get true do
    {id: api_user.id, name: api_user.name, role: api_user.role}
  end
end
