# frozen_string_literal: true

# The named person who reviewed a needs_review version's warnings. One per version: it is what
# lets that version be activated.
class WarningAcknowledgement < ActiveRecord::Base
  belongs_to :package_version
  belongs_to :user
end
