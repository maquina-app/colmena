# frozen_string_literal: true

require "test_helper"

class KeyRotationTest < ColmenaTest
  OLD = ENV.fetch("COLMENA_KEY")
  NEW = "1" * 64

  def teardown
    Colmena::Encryption.configure!(OLD, previous_key: nil)
  end

  test "reencrypts all rows atomically" do
    Session.start!(user: users(:viewer), ip: "203.0.113.9", user_agent: "Probe", verified: true)
    memory = AgentMemory.create!(package: packages(:support_triage), key: "contact", value: {"email" => "maria@example.com"}, byte_size: 31)
    Colmena::Encryption.configure!(NEW, previous_key: OLD)

    count = KeyRotation.run!

    Colmena::Encryption.configure!(NEW, previous_key: nil)
    assert_operator count, :>=, User.count + Secret.count
    assert_equal "Ana Owner", users(:owner).name
    assert_equal users(:owner), User.find_by(email_address: "ana@example.com")
    assert_equal "203.0.113.9", Session.last.ip
    assert_equal "CI push", api_tokens(:ci_push).name
    assert_equal SLACK_SECRET, secrets(:slack_bot).value
    assert_equal({"email" => "maria@example.com"}, memory.reload.value)
    assert_equal({"count" => count}, AuditEvent.find_by(action: "key.rotated").data)
  end

  test "a row that can't be decrypted rolls everything back" do
    Colmena::Encryption.configure!("2" * 64, previous_key: nil)
    Secret.store(name: "planted", value: "undecryptable-under-both", by: users(:owner))
    Colmena::Encryption.configure!(NEW, previous_key: OLD)
    before = raw_rows

    assert_raises(ActiveRecord::Encryption::Errors::Decryption) { KeyRotation.run! }

    assert_equal before, raw_rows
    refute AuditEvent.exists?(action: "key.rotated")
  end

  test "rotates every model that declares encrypts" do
    declaring = Dir[File.expand_path("../../app/models/*.rb", __dir__)]
      .select { File.read(it).match?(/^\s*encrypts /) }
      .map { File.basename(it, ".rb").camelize.constantize }

    assert_equal declaring.sort_by(&:name), KeyRotation.models
    assert_includes KeyRotation.models, Secret
  end

  test "run outputs and trigger delivery URLs are rotated, files in small batches" do
    assert_includes KeyRotation.models, RunOutput
    assert_includes KeyRotation.models, Trigger
    assert_equal [:content], RunOutput.encrypted_attributes.to_a
    assert_includes Trigger.encrypted_attributes, :delivery_url
    assert_equal 20, KeyRotation.batch_size(RunOutput)
    assert_equal 1000, KeyRotation.batch_size(Secret)
  end

  test "rotation clears the key backup confirmation" do
    Setting.current.confirm_key_backup!(by: users(:owner))
    Colmena::Encryption.configure!(NEW, previous_key: OLD)
    KeyRotation.run!

    refute Setting.current.key_backup_confirmed?
  end

  private

  def raw_rows
    connection = ActiveRecord::Base.lease_connection
    %w[users api_tokens secrets].to_h { [it, connection.select_rows("SELECT * FROM #{it} ORDER BY id")] }
  end
end
