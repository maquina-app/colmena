# frozen_string_literal: true

# One line of a run's conversation, in order: exactly what the model saw, with personal data as
# placeholders (<EMAIL_1>). The content is encrypted; the tool name is the tool's identifier.
class RunMessage < ActiveRecord::Base
  ROLES = %w[system user assistant tool].freeze
  MAX_CONTENT = 64 * 1024

  belongs_to :run

  encrypts :content

  validates :role, inclusion: {in: ROLES}
  validates :position, numericality: {only_integer: true, greater_than_or_equal_to: 0}

  before_validation { self.content = content.to_s[0, MAX_CONTENT] if content }
end
