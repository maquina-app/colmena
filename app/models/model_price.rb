# frozen_string_literal: true

require "bigdecimal"

# What the team pays for one model on one provider, in USD per million tokens, kept as integer
# micro-dollars. The worker hands it to ruby_llm (Configuration#price), so a call to a model the
# registry doesn't price (an Ollama model) gets a cost, and a price left blank keeps ruby_llm's.
class ModelPrice < ActiveRecord::Base
  # The prices, as ruby_llm's Configuration#price names them.
  KINDS = %w[input output cache_read].freeze
  # Micro-dollars in a dollar (as Run::MICROS, which loads after this model).
  MICROS = 1_000_000
  # $10,000 per million tokens: far above any model's price, so a slip of the decimal point shows.
  MAX_MICROS = 10_000 * MICROS
  # A price as typed: up to five digits, then up to six decimals after a point or a comma. Checked
  # before BigDecimal, which would round "1e99999999" into a huge Integer and stall the reactor.
  DOLLARS = /\A\d{1,5}(?:[.,]\d{1,6})?\z/

  belongs_to :provider_config

  normalizes :model, with: -> { it.strip.presence }

  validates :model, presence: true, length: {maximum: 200}, uniqueness: {scope: :provider_config_id}
  validate :prices_are_numbers
  validate :prices_in_range
  validate :priced

  # The dollars typed into the form ("0.30", or "0,30" with a decimal comma), each blank for none.
  def prices=(dollars)
    dollars = dollars.to_h.stringify_keys
    @typed = KINDS.to_h { [it, dollars[it].to_s.strip] }
    @typed.each { |kind, text| self[:"#{kind}_micros"] = self.class.micros(text) }
  end

  # "0.3" for 300000 micros; nil without a price.
  def dollars(kind)
    micros = self[:"#{kind}_micros"]
    micros && (BigDecimal(micros) / MICROS).to_s("F").delete_suffix(".0")
  end

  # What the form shows for kind: as typed, so a value that isn't a number comes back with its error.
  def typed(kind) = @typed&.dig(kind).presence || dollars(kind)

  # The prices the worker's provider binding carries ({"input" => "0.3", …}), only those set.
  def to_worker = KINDS.filter_map { |kind| [kind, dollars(kind)] if self[:"#{kind}_micros"] }.to_h

  # "0.30" or "0,30" → 300000; nil when blank or not a plain decimal (#prices_are_numbers says which).
  def self.micros(text)
    (BigDecimal(text.tr(",", ".")) * MICROS).round if text.to_s.match?(DOLLARS)
  end

  # DELETE /providers/:id/prices/:price_id: the row, then the workers on the provider restart.
  def remove!(by:)
    transaction do
      destroy!
      AuditEvent.record!(actor: by, action: "provider.price_removed", subject: provider_config, data: {model:, prices: to_worker})
    end
    provider_config.reconfigure_workers!
  end

  private

  def prices_are_numbers
    @typed&.each { |kind, text| errors.add(:"#{kind}_micros", :not_a_number) if text.present? && self[:"#{kind}_micros"].nil? }
  end

  def prices_in_range
    KINDS.each do |kind|
      micros = self[:"#{kind}_micros"]
      errors.add(:"#{kind}_micros", :invalid) unless micros.nil? || micros.between?(0, MAX_MICROS)
    end
  end

  def priced
    errors.add(:base, :no_price) if KINDS.all? { self[:"#{it}_micros"].nil? && @typed&.dig(it).blank? }
  end
end
