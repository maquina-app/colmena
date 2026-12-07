# frozen_string_literal: true

require_relative "../../../lib/colmena/broadcaster"

# What a package binding can point at (ProviderConfig, McpServer, Secret): changing it restarts
# the workers of the versions bound to it (PackageBinding.reconfigure_workers!), which interrupts
# their runs in a worker. The record keeps how many, so the page that changed it can say so.
module BindingTarget
  extend ActiveSupport::Concern

  # The runs (Run::Stake) the last #reconfigure_workers! interrupted; nil before one.
  attr_reader :interrupted

  # Restarts the bound versions' workers, counting first what that interrupts. Answers their ids.
  def reconfigure_workers!(broadcaster: Colmena::Broadcaster)
    @interrupted = Run.at_stake(PackageBinding.where(target: self).select(:package_version_id))
    PackageBinding.reconfigure_workers!(self, broadcaster:)
  end
end
