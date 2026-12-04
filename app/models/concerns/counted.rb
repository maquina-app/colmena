# frozen_string_literal: true

# Failure counters whose thresholds must hold when two requests fail at once. increment! adds in
# SQL but leaves the value loaded at the start of the request plus one, so two racing requests
# could both see 9 and step over 10. count_up! adds in SQL and reads back what the database holds.
module Counted
  extend ActiveSupport::Concern

  # Adds one to attribute in SQL and returns the stored value, also set on this instance.
  def count_up!(attribute)
    self.class.update_counters(id, attribute => 1)
    value = self.class.where(id:).pick(attribute)
    self[attribute] = value
    clear_attribute_change(attribute)
    value
  end
end
