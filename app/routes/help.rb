# frozen_string_literal: true

require_relative "../../lib/colmena/help"

# GET /help and /help/webhooks: docs/user-guide.md and docs/webhooks.md, rendered at build time
# (rake help:build) into app/help/. Every signed-in role; English whatever the reader's locale.
App.hash_branch("help") do |r|
  authorize! :read

  r.get(true) { view "help/show", locals: {guide: Colmena::Help::USER_GUIDE} }

  r.get("webhooks") { view "help/show", locals: {guide: Colmena::Help::WEBHOOKS} }
end
