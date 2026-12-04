# frozen_string_literal: true

require "test_helper"

class EncryptionTest < ColmenaTest
  class Probe < ActiveRecord::Base
    self.table_name = "encryption_probes"

    encrypts :email, deterministic: true, downcase: true
    encrypts :note
  end

  def setup
    connection.create_table(:encryption_probes, force: true) do |t|
      t.string :email
      t.text :note
    end
  end

  def teardown
    connection.drop_table(:encryption_probes, if_exists: true)
  end

  test "keys are derived from COLMENA_KEY and differ per purpose" do
    keys = Colmena::Encryption.derive_keys("0" * 64)

    assert_equal keys, Colmena::Encryption.derive_keys("0" * 64)
    refute_equal keys, Colmena::Encryption.derive_keys("1" * 64)
    assert_equal 3, keys.values.uniq.size
    refute_includes keys.values, "0" * 64
  end

  test "legacy SHA1 defaults are off" do
    config = ActiveRecord::Encryption.config

    assert_equal OpenSSL::Digest::SHA256, config.hash_digest_class
    assert_empty config.previous_schemes, "no SHA1 fallback scheme"
    refute config.support_unencrypted_data
  end

  test "encrypted columns store ciphertext and read back plaintext" do
    probe = Probe.create!(email: "maria@example.com", note: "CURP ABCD000000HDFXXX00")
    raw = connection.select_one("SELECT email, note FROM encryption_probes WHERE id = #{probe.id}")

    refute_includes raw["email"], "maria"
    refute_includes raw["note"], "CURP"
    assert_equal "CURP ABCD000000HDFXXX00", Probe.find(probe.id).note
  end

  test "deterministic columns can be queried" do
    Probe.create!(email: "Maria@Example.com")

    assert Probe.exists?(email: "maria@example.com")
  end

  test "encrypted attributes are hidden from inspect" do
    probe = Probe.new(email: "maria@example.com", note: "secret note")

    refute_includes probe.inspect, "maria@example.com"
    refute_includes probe.inspect, "secret note"
  end

  test "previous key decrypts old ciphertext" do
    old_key, new_key = "a" * 64, "b" * 64
    Colmena::Encryption.configure!(old_key, previous_key: nil)
    probe = Probe.create!(email: "maria@example.com", note: "written under A")

    Colmena::Encryption.configure!(new_key, previous_key: nil)
    assert_raises(ActiveRecord::Encryption::Errors::Decryption) { Probe.find(probe.id).note }

    Colmena::Encryption.configure!(new_key, previous_key: old_key)
    assert_equal "written under A", Probe.find(probe.id).note
    assert_equal probe.id, Probe.find_by(email: "maria@example.com")&.id
  ensure
    Colmena::Encryption.configure!(ENV.fetch("COLMENA_KEY"), previous_key: nil)
  end

  private

  def connection = ActiveRecord::Base.lease_connection
end
