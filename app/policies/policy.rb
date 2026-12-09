# frozen_string_literal: true

# Who may do what, by role. Routes call authorize!(action, subject); views call can?.
module Policy
  RULES = {
    manage_team: %w[owner],
    manage_instance: %w[owner],
    manage_providers: %w[owner],
    approve_stdio: %w[owner],
    manage_connections: %w[owner maintainer],
    connect_mcp: %w[owner maintainer operator],
    manage_api_tokens: %w[owner maintainer],
    manage_packages: %w[owner maintainer],
    manage_triggers: %w[owner maintainer],
    # Turning a webhook's trusted input on: a maintainer's say-so alone would let one person hand
    # an outside sender the agent's own permissions.
    trust_webhook_input: %w[owner],
    diagnose: %w[owner maintainer],
    decide: %w[owner maintainer operator],
    # A saved file holds the real values the redaction placeholders stood for, so only people who
    # run agents read it (download or preview); a viewer sees names, types and sizes.
    download_outputs: %w[owner maintainer operator],
    run: %w[owner maintainer operator],
    read: %w[owner maintainer operator viewer]
  }.freeze

  # False for nobody or a removed user. A maintainer manages only their own API tokens.
  def self.can?(user, action, subject = nil)
    return false if user.nil? || user.deactivated?
    return false unless RULES.fetch(action).include?(user.role)
    return subject.user_id == user.id if action == :manage_api_tokens && subject.is_a?(ApiToken) && !user.owner?

    true
  end
end
