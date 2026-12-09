# frozen_string_literal: true

require "net/http"

# A model provider the team pays for. Saved only after a test request to the provider answers
# 2xx; the key lives in a provider-scope Secret. The test call runs outside any transaction,
# never reads the response body into memory and never logs the exception message.
class ProviderConfig < ActiveRecord::Base
  include BindingTarget

  PROVIDERS = {
    "openai" => {name: "OpenAI", base_url: "https://api.openai.com/v1", path: "/models", auth: :bearer, key_required: true},
    "anthropic" => {name: "Anthropic", base_url: "https://api.anthropic.com/v1", path: "/models", auth: :anthropic, key_required: true},
    "gemini" => {name: "Gemini", base_url: "https://generativelanguage.googleapis.com/v1beta", path: "/models", auth: :google, key_required: true},
    "ollama" => {name: "Ollama", base_url: "http://localhost:11434/v1", path: "/models", auth: :bearer, key_required: false},
    "openai_compatible" => {name: "OpenAI-compatible", base_url: nil, path: "/models", auth: :bearer, key_required: false}
  }.freeze
  EDITABLE = %w[base_url default_model].freeze
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10
  NETWORK_ERRORS = [SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Timeout::Error, Net::HTTPBadResponse, Net::ProtocolError].freeze
  PER_PAGE = 50

  belongs_to :secret, optional: true
  belongs_to :created_by, class_name: "User"
  has_many :model_prices, -> { order(:model) }, dependent: :delete_all

  # The key typed into the form; stored only in the Secret.
  attr_accessor :api_key

  normalizes :label, :base_url, :default_model, with: -> { it.strip.presence }

  validates :provider, inclusion: {in: PROVIDERS.keys}
  validates :label, presence: true, uniqueness: true, length: {maximum: 80}
  validates :base_url, length: {maximum: 2048}
  validates :default_model, length: {maximum: 200}
  validates :base_url, presence: true, if: -> { provider == "openai_compatible" }
  validate :base_url_is_http, if: -> { base_url.present? }
  # A key travels in a header: a line break or control character can't be sent.
  validate :api_key_fits_a_header, if: -> { api_key&.match?(/\p{Cc}/) }

  # POST /providers: tests the key, then saves the config and its secret and records
  # provider.added. Returns the config, unsaved with errors when invalid or refused.
  def self.add(attributes, by:)
    attributes = attributes.to_h.stringify_keys
    provider = attributes["provider"].to_s
    config = new(provider:, label: attributes["label"].to_s.strip.presence || PROVIDERS.dig(provider, :name),
      base_url: attributes["base_url"].to_s, default_model: attributes["default_model"].to_s, created_by: by)
    config.api_key = attributes["api_key"].to_s.strip.presence
    config.validate
    config.errors.add(:api_key, :blank) if config.key_required? && config.api_key.nil?
    return config unless config.errors.empty? && config.answers?(config.api_key)

    transaction do
      config.save!
      config.update!(secret: Secret.store_for!(config, scope: "provider", value: config.api_key, by:)) if config.api_key
      AuditEvent.record!(actor: by, action: "provider.added", subject: config)
    end
    config
  rescue ActiveRecord::RecordNotUnique # the same label saved while the test call ran
    config.errors.add(:label, :taken)
    config
  end

  def display_name = PROVIDERS.dig(provider, :name)

  def key_required? = PROVIDERS.dig(provider, :key_required) || false

  # The base URL the test call and the worker use. RubyLLM 2.2.3 talks to Ollama through its
  # OpenAI-compatible API, so ollama_api_base must end in /v1 (`http://localhost:11434/v1`): an
  # Ollama address with no path gets /v1, so one saved as `http://localhost:11434` still works.
  def effective_base_url
    url = base_url || PROVIDERS.dig(provider, :base_url)
    (provider == "ollama" && url.to_s.match?(%r{\Ahttps?://[^/]+/?\z}i)) ? "#{url.chomp("/")}/v1" : url
  end

  # PUT /providers/:id/key: tests the new key, then replaces it (secret.replaced). False with errors.
  def replace_key!(new_key, by:)
    self.api_key = new_key.to_s.strip.presence
    return errors.add(:api_key, :blank) && false if api_key.nil? || secret.nil?
    return false unless valid? && answers?(api_key)
    return errors.add(:api_key, :invalid) && false unless secret.replace!(api_key, by:)

    reconfigure_workers!
    true
  end

  # PATCH /providers/:id: base URL, default model and optionally a new key (provider.updated
  # with the changed key names). The stored key is tested only against the address it was saved
  # for: a new scheme, host or port needs the key typed again, so it can't be sent elsewhere.
  # False with errors.
  def update_by(attributes, by:)
    attributes = attributes.to_h.stringify_keys
    origin = endpoint_origin
    assign_attributes(attributes.slice(*EDITABLE))
    self.api_key = attributes["api_key"].to_s.strip.presence if secret
    changed_keys = (changed & EDITABLE) + (api_key ? ["api_key"] : [])
    return false unless valid?
    return errors.add(:api_key, :retype_for_new_address) && false if secret && api_key.nil? && endpoint_origin != origin
    return false unless answers?(api_key || secret&.value)

    saved = transaction do
      save!
      raise ActiveRecord::Rollback if api_key && !secret.replace!(api_key, by:)
      AuditEvent.record!(actor: by, action: "provider.updated", subject: self, data: {changed: changed_keys})
      true
    end
    return errors.add(:api_key, :invalid) && false unless saved

    # The default model only prefills the binding form: workers never read it.
    reconfigure_workers! if (changed_keys - ["default_model"]).any?
    true
  end

  # DELETE /providers/:id: the config and its secret.
  def remove!(by:)
    transaction do
      destroy!
      secret&.destroy!
      AuditEvent.record!(actor: by, action: "provider.removed", subject: self, data: {label:})
    end
    reconfigure_workers!
  end

  # POST /providers/:id/prices: model and its prices (ModelPrice#prices=), saved over the model's
  # row if it has one (provider.price_saved), then the workers on this provider restart so their
  # runs bill at it. Answers the price, unsaved with errors when invalid.
  def save_price(attributes, by:)
    attributes = attributes.to_h.stringify_keys
    price = model_prices.find_or_initialize_by(model: attributes["model"].to_s.strip)
    price.prices = attributes.slice(*ModelPrice::KINDS)
    return price unless price.valid?

    transaction do
      price.save!
      AuditEvent.record!(actor: by, action: "provider.price_saved", subject: self, data: {model: price.model, prices: price.to_worker})
    end
    reconfigure_workers!
    price
  rescue ActiveRecord::RecordNotUnique # the same model saved by someone else meanwhile
    price.errors.add(:model, :taken)
    price
  end

  # A provider binding for the worker on model: the address, key, model and the team's price for it.
  def worker_binding(model)
    price = model_prices.find_by(model:)&.to_worker
    {"provider" => provider, "api_key" => secret&.value, "base_url" => effective_base_url, "model" => model, "price" => price}.compact
  end

  # Whether the provider answers the test request with 2xx for key; adds the error otherwise.
  def answers?(key)
    uri = URI.parse("#{effective_base_url.to_s.chomp("/")}#{PROVIDERS.dig(provider, :path)}")
    status = test_request(uri, key)
    return true if status.between?(200, 299)

    if [401, 403].include?(status)
      errors.add(:api_key, :provider_refused)
    else
      errors.add(:base_url, :provider_status, status:)
    end
    false
  rescue *NETWORK_ERRORS, URI::InvalidURIError
    errors.add(:base_url, :unreachable, host: uri&.host || effective_base_url)
    false
  end

  private

  def test_request(uri, key)
    request = Net::HTTP::Get.new(uri)
    auth_headers(key).each { |name, value| request[name] = value }

    # The status is all it needs: return before the body is read, so a provider that streams
    # an endless body can't hold the request open.
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
      http.request(request) { |response| return response.code.to_i }
    end
  end

  def endpoint_origin
    uri = URI.parse(effective_base_url.to_s)
    [uri.scheme, uri.host, uri.port]
  rescue URI::InvalidURIError
    nil
  end

  def api_key_fits_a_header = errors.add(:api_key, :invalid)

  def auth_headers(key)
    case PROVIDERS.dig(provider, :auth)
    when :anthropic then {"x-api-key" => key.to_s, "anthropic-version" => "2023-06-01"}
    when :google then {"x-goog-api-key" => key.to_s}
    else key ? {"authorization" => "Bearer #{key}"} : {}
    end
  end

  def base_url_is_http
    uri = URI.parse(base_url)
    errors.add(:base_url, :invalid) unless uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    errors.add(:base_url, :invalid)
  end
end
