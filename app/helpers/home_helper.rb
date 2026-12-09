# frozen_string_literal: true

# The home page's first steps: shown until the instance has run anything, to whoever can bring
# it there (owner, maintainer). Each step knows if it is done, where it is done, who may do it,
# and what holds it up.
module HomeHelper
  FirstStep = Data.define(:key, :done, :href, :allowed, :optional, :blocked) do
    def initialize(optional: false, blocked: nil, **) = super
  end

  # nil once a run exists or for someone who can't upload agents; the steps otherwise, in order.
  # Inviting the team is optional: it never holds up the run, so it is never the next step. An
  # uploaded agent whose first version still waits for a second person's approval can't run yet.
  def first_steps
    return if Run.exists? || !can?(:manage_packages)

    uploaded = Package.exists?
    runnable = Package.where.not(active_version_id: nil).exists?
    [FirstStep.new(key: "provider", done: ProviderConfig.exists?, href: "/connections", allowed: can?(:manage_providers)),
      FirstStep.new(key: "agent", done: uploaded, href: "/agents/new", allowed: true),
      FirstStep.new(key: "run", done: false, href: "/agents", allowed: can?(:run), blocked: ("approval" if uploaded && !runnable)),
      FirstStep.new(key: "team", done: User.active.where.not(id: current_user.id).exists? || Invitation.exists?, href: "/team",
        allowed: can?(:manage_team), optional: true)]
  end

  # The step whose action is the page's one primary button: the first required one not done.
  def next_first_step(steps) = steps.find { !it.done && !it.optional && it.allowed && !it.blocked }
end
