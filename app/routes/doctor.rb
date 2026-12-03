# frozen_string_literal: true

require_relative "../../lib/colmena/doctor"

# GET /doctor: the instance's checks, the same ones `bin/colmena doctor` prints.
# A 404 in production until the page sits behind owner/maintainer; otherwise 200 even when a check fails.
App.hash_branch("doctor") do |r|
  next unless Colmena::Doctor.page_enabled?

  r.get true do
    view "doctor/show", locals: {checks: Colmena::Doctor.new.checks}
  end
end
