# frozen_string_literal: true

# bin/colmena rotate-key: re-encrypts every encrypted attribute under COLMENA_KEY while
# COLMENA_PREVIOUS_KEY still decrypts the old rows. One transaction: any failure rolls back all.
module KeyRotation
  # Every model that declares `encrypts` (app/app.rb loads them all), so one added later is
  # rotated too instead of becoming unreadable once COLMENA_PREVIOUS_KEY is removed.
  def self.models = ActiveRecord::Base.descendants.select { it.encrypted_attributes.present? && it.table_exists? }.sort_by(&:name)

  # Rows loaded at once, per model: a model whose rows are large (RunOutput, up to 2 MiB each)
  # declares a smaller ROTATION_BATCH, so a rotation never loads every file at once.
  BATCH = 1000

  def self.batch_size(model) = model.const_defined?(:ROTATION_BATCH, false) ? model::ROTATION_BATCH : BATCH

  # The number of rows re-encrypted. Clears the key-backup confirmation (the new key has not
  # been backed up yet) and records key.rotated.
  def self.run!
    ActiveRecord::Base.transaction do
      count = models.sum do |model|
        model.find_each(batch_size: batch_size(model)).count(&:encrypt)
      end
      Setting.current&.update_columns(key_backup_confirmed_at: nil, key_backup_confirmed_by_id: nil)
      AuditEvent.record!(actor: nil, action: "key.rotated", subject: nil, data: {count:})
      count
    end
  end
end
