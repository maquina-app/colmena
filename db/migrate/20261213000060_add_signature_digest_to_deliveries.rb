# The SHA-256 of the signature an accepted webhook delivery carried. Colmena's, GitHub's and
# Linear's signatures don't cover the delivery id header, so a captured request replayed with a new
# id is caught here instead (Trigger#accept). Not the signature itself, and never reversible to the body.
class AddSignatureDigestToDeliveries < ActiveRecord::Migration[8.1]
  def change
    add_column :deliveries, :signature_digest, :string
    add_index :deliveries, [:trigger_id, :signature_digest], unique: true
  end
end
