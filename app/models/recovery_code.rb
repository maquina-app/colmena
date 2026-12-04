# frozen_string_literal: true

# One-time codes for a lost phone: "xxxxx-xxxxx", lowercase base32, stored only as a digest.
class RecoveryCode < ActiveRecord::Base
  COUNT = 10
  ALPHABET = "abcdefghijklmnopqrstuvwxyz234567"
  FORMAT = /\A[a-z2-7]{5}-[a-z2-7]{5}\z/

  belongs_to :user

  scope :unused, -> { where(used_at: nil) }

  # Replaces the user's codes with COUNT new ones and returns their plaintext, the only time it exists.
  def self.generate_for!(user)
    codes = Array.new(COUNT) { random_code }
    transaction do
      where(user:).delete_all
      codes.each { |code| create!(user:, code_digest: TokenDigestible.digest(code)) }
    end
    codes
  end

  def self.random_code
    2.times.map { Array.new(5) { ALPHABET[SecureRandom.random_number(32)] }.join }.join("-")
  end

  # Spaces and case don't matter; the dash may be left out.
  def self.normalize(code)
    code = code.to_s.downcase.gsub(/[^a-z2-7]/, "")
    "#{code[0, 5]}-#{code[5..]}" if code.size == 10
  end

  # Marks the user's matching unused code as used. True only for the request whose conditional
  # UPDATE claimed it, so two requests racing with one code can't both get in.
  def self.redeem(user, code)
    code = normalize(code) or return false
    unused.where(user:, code_digest: TokenDigestible.digest(code)).update_all(used_at: Time.current) == 1
  end
end
