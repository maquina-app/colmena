# Bearer webhooks sign nothing, so a captured request replays for as long as its token works.
# require_idempotency_key refuses a request without an Idempotency-Key: the model turns it on for
# each new bearer trigger, and existing triggers keep answering as before (false). A new or
# replaced bearer token stops working at secret_expires_at; tokens made before this never expire.
class AddReplayGuardsToTriggers < ActiveRecord::Migration[8.1]
  def change
    add_column :triggers, :require_idempotency_key, :boolean, default: false, null: false
    add_column :triggers, :secret_expires_at, :datetime
  end
end
