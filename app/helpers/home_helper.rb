# frozen_string_literal: true

# The home page's first steps: shown until the instance has run anything, to whoever can bring
# it there (owner, maintainer). Each step knows if it is done, where it is done and who may do it.
module HomeHelper
  FirstStep = Struct.new(:key, :done, :href, :allowed, :optional)

  # nil once a run exists or for someone who can't upload agents; the steps otherwise, in order.
  # Inviting the team is optional: it never holds up the run, so it is never the next step.
  def first_steps
    return if Run.exists? || !can?(:manage_packages)

    [FirstStep.new("provider", ProviderConfig.exists?, "/connections", can?(:manage_providers), false),
      FirstStep.new("agent", Package.exists?, "/agents/new", true, false),
      FirstStep.new("run", false, "/agents", can?(:run), false),
      FirstStep.new("team", User.active.where.not(id: current_user.id).exists? || Invitation.exists?, "/team", can?(:manage_team), true)]
  end

  # The step whose action is the page's one primary button: the first required one not done.
  def next_first_step(steps) = steps.find { !it.done && !it.optional && it.allowed }
end
