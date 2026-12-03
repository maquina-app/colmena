# frozen_string_literal: true

module Colmena
  # Backs /up: the process answers and the database responds.
  module Health
    def self.ok?
      ActiveRecord::Base.with_connection { |connection| connection.select_value("SELECT 1") == 1 }
    rescue
      false
    end
  end
end
