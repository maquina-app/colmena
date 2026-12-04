# frozen_string_literal: true

require_relative "../../lib/colmena/doctor"

# GET /doctor: the instance's checks, the same ones `bin/colmena doctor` prints. Owner and
# maintainer only; 200 even when a check fails.
App.hash_branch("doctor") do |r|
  authorize! :diagnose

  r.get true do
    view "doctor/show", locals: {checks: Colmena::Doctor.new.checks}
  end
end
