# frozen_string_literal: true

require_relative "../../lib/colmena/whats_new"

# GET /whats_new: what changed, in plain words, and this copy's version. Every signed-in role.
App.hash_branch("whats_new") do |r|
  authorize! :read

  r.get(true) { view "whats_new/show", locals: {releases: Colmena::WhatsNew::RELEASES} }
end
