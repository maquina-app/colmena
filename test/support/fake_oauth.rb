# frozen_string_literal: true

require "json"

# Colmena::OAuth's transport seam, scripted by URL: each "METHOD url" (or bare url) answers the
# next scripted [status, body, headers] (the last one repeats); an unscripted URL is unreachable.
# Records every call as [method, url, form or json].
class FakeOAuth < Struct.new(:script, :calls)
  MCP_URL = "https://mcp.linear.example/mcp"
  ISSUER = "https://auth.linear.example"
  TOKEN_URL = "#{ISSUER}/oauth/token"

  def self.discovery(cimd: true, registration: false, pkce: %w[S256], token_endpoint: TOKEN_URL, authorization_endpoint: "#{ISSUER}/authorize",
    sends_iss: nil, token: [200, {"access_token" => "at-1", "refresh_token" => "rt-1", "expires_in" => 3600}])
    new({
      "GET #{MCP_URL}" => [401, "", {"www-authenticate" => %(Bearer resource_metadata="https://mcp.linear.example/.well-known/oauth-protected-resource/mcp")}],
      "GET https://mcp.linear.example/.well-known/oauth-protected-resource/mcp" => [200, {"resource" => MCP_URL, "authorization_servers" => [ISSUER], "scopes_supported" => %w[read write]}],
      "GET #{ISSUER}/.well-known/oauth-authorization-server" => [200, {
        "issuer" => ISSUER, "authorization_endpoint" => authorization_endpoint, "token_endpoint" => token_endpoint,
        "code_challenge_methods_supported" => pkce, "client_id_metadata_document_supported" => cimd,
        "registration_endpoint" => (registration ? "#{ISSUER}/register" : nil), "authorization_response_iss_parameter_supported" => sends_iss
      }.compact],
      "POST #{ISSUER}/register" => [201, {"client_id" => "registered-client", "client_secret" => "registered-secret"}],
      "POST #{TOKEN_URL}" => token
    })
  end

  def initialize(script = {}) = super(script.transform_values { it.first.is_a?(Array) ? it : [it] }, [])

  def call(method, url, form: nil, json: nil)
    calls << [method, url, form || json]
    answers = script["#{method.to_s.upcase} #{url}"] || script[url] or raise Colmena::OAuth::Failure, :unreachable
    status, body, headers = (answers.size > 1) ? answers.shift : answers.first
    raise Colmena::OAuth::Failure, :unreachable if status == :unreachable

    Colmena::OAuth::Response.new(status, headers || {}, body.is_a?(String) ? body : JSON.generate(body))
  end

  # Scripts the next answers of "METHOD url".
  def on(key, *answers) = script[key] = answers

  def posts_to(url) = calls.select { it[0] == :post && it[1] == url }
end

# An OAuth MCP server at FakeOAuth::MCP_URL and its team grant, for tests that include this.
module OAuthFixtures
  PUBLIC_RESOLVER = FakeResolver.new(["93.184.215.14"])

  def oauth_server!(name = "linear", by: users(:maintainer))
    McpServer.new(name:, transport: "http", url: FakeOAuth::MCP_URL, auth_kind: "oauth", created_by: by).tap do
      it.resolver = PUBLIC_RESOLVER
      it.save!
    end
  end

  def connect!(server, access_expires_at: 1.hour.from_now, refresh_token: "rt-1", by: users(:maintainer))
    McpConnection.create!(mcp_server: server, connected_by: by, connected_at: Time.current, token_endpoint: FakeOAuth::TOKEN_URL,
      issuer: FakeOAuth::ISSUER, resource: FakeOAuth::MCP_URL, access_expires_at:,
      credentials: {"access_token" => "at-0", "refresh_token" => refresh_token, "client_id" => "https://colmena.example.mx/oauth/client.json"}.compact)
  end

  def public_url!(url = "https://colmena.example.mx") = Setting.current.update!(public_url: url)

  # Binds server as the version's MCP requirement `name`.
  def bind!(version, server, name = "linear")
    PackageBinding.where(package_version: version, kind: "mcp", requirement: name).delete_all
    PackageBinding.new(package_version: version, kind: "mcp", requirement: name, target: server, bound_by: users(:maintainer)).save!(validate: false)
  end
end
