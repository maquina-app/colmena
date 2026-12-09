# frozen_string_literal: true

require_relative "../../lib/colmena/doctor"

# GET /doctor: the instance's checks, the same ones `bin/colmena doctor` prints. The sandbox and
# workers checks show what the intake runner's and supervisors' boot probes found, without mxc's reason (it can name server paths:
# only the CLI prints it). Owner and maintainer only; 200 even when a check fails.
App.hash_branch("doctor") do |r|
  authorize! :diagnose

  r.get true do
    view "doctor/show", locals: {checks: Colmena::Doctor.new(boot_probe: Runtime::IntakeRunner.default, workers: Runtime::Supervisors.default, backups: Colmena::Backup.directory,
      proxies: Colmena::TrustedProxies, tokens: Trigger.never_expiring_tokens).checks}
  end
end
