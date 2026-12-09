# frozen_string_literal: true

# A failed or interrupted run one person has already looked at, so the top bar's count leaves it
# out until they next open the whole Ejecuciones list, which clears these (User#saw_runs!).
class SeenFailure < ActiveRecord::Base
  belongs_to :user
  belongs_to :run
end
