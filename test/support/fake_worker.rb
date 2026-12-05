# frozen_string_literal: true

require "json"
require "socket"
require "tmpdir"

# A worker in reflect mode on a real unix socket: reads one NDJSON request per connection and
# answers the scripted reflection (the payload in the spec's references) on one line.
class FakeWorker
  REFLECTION = {
    "agents" => [{
      "class" => "SupportTriage",
      "tools" => [{"name" => "reply_to_ticket", "capability" => "write"}],
      "mcp" => [{"name" => "linear", "allow" => ["get_issue", "list_comments"]}],
      "fetch_allow" => ["docs.acme.mx"], "sandbox" => "virtual", "permissions" => "read_only"
    }]
  }.freeze

  # The reflection a package with exactly this manifest would produce.
  def self.reflection_for(manifest)
    capabilities = manifest.fetch("capabilities", {})
    tools = %w[read write shell pay].flat_map { |capability| Array(capabilities[capability]).map { {"name" => it, "capability" => capability} } }
    mcp = manifest.fetch("mcp", {}).map { |name, server| {"name" => name, "allow" => server.fetch("allow", [])} }
    {"agents" => [{"class" => "Agent", "tools" => tools, "mcp" => mcp, "fetch_allow" => Array(capabilities["fetch"])}]}
  end

  attr_reader :requests

  def initialize(reflection = REFLECTION)
    @reflection = reflection
    @requests = []
    @dir = Dir.mktmpdir("fake-worker")
    @server = UNIXServer.new(socket_path)
    @thread = Thread.new { loop { answer(@server.accept) } }
  end

  def socket_path = File.join(@dir, "worker.sock")

  def reflector = Intake::Reflector.new(socket_path:, timeout: 5)

  def close
    @thread.kill
    @server.close
    FileUtils.rm_rf(@dir)
  end

  private

  def answer(client)
    @requests << JSON.parse(client.gets.to_s)
    client.write("#{JSON.generate(@reflection)}\n")
  ensure
    client&.close
  end
end
