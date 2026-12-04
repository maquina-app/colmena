# frozen_string_literal: true

# bin/colmena rotate-key: re-encrypts every encrypted attribute under COLMENA_KEY while
# COLMENA_PREVIOUS_KEY still decrypts the old rows. One transaction: any failure rolls back all.
module KeyRotation
  # Every model that declares `encrypts` (app/app.rb loads them all), so one added later is
  # rotated too instead of becoming unreadable once COLMENA_PREVIOUS_KEY is removed.
  def self.models = ActiveRecord::Base.descendants.select { it.encrypted_attributes.present? && it.table_exists? }.sort_by(&:name)

  # The number of rows re-encrypted. Clears the key-backup confirmation (the new key has not
  # been backed up yet) and records key.rotated.
  def self.run!
    ActiveRecord::Base.transaction do
      count = models.sum do |model|
        model.find_each.count(&:encrypt)
      end
      Setting.current&.update_columns(key_backup_confirmed_at: nil, key_backup_confirmed_by_id: nil)
      AuditEvent.record!(actor: nil, action: "key.rotated", subject: nil, data: {count:})
      count
    end
  end
end
