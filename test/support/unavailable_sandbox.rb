# frozen_string_literal: true

# An Intake::Sandbox stand-in for a host that can't run it: built the way Intake::Cell builds its
# per-call sandbox, it answers supported? false, and anything that tries to run it fails.
UnavailableSandbox = Struct.new(:readable, :writable, :directory, :env, :timeout, :backend) do
  def availability = SandboxAvailability.unavailable
end

# What Intake::Sandbox.availability answers, for the runner's boot probe and Colmena::Doctor.
SandboxAvailability = Struct.new(:supported?, :reason, :remediation, :runs_on) do
  def self.ready = new(supported?: true, runs_on: :landlock)

  def self.unavailable = new(supported?: false, reason: "Landlock is not enabled in this kernel", remediation: "Boot with lsm=landlock")
end

# A sandbox class double that answers only availability.
SandboxProbe = Struct.new(:availability)
