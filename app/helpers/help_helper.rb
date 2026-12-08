# frozen_string_literal: true

module HelpHelper
  # Context links into the in-app guides (components/help_link): topic => path. Each anchor must
  # be a heading id in app/help/*.html; test/routes/help_test.rb fails when one isn't.
  TOPICS = {
    inbox: "/help#the-inbox",
    runs: "/help#runs",
    triggers: "/help#triggers",
    schedules: "/help#schedules",
    webhooks: "/help/webhooks",
    providers: "/help#model-providers",
    secrets: "/help#secrets-and-mcp-servers",
    findings: "/help#intake-and-findings",
    memory: "/help#memory"
  }.freeze

  def help_path(topic) = TOPICS.fetch(topic)
end
