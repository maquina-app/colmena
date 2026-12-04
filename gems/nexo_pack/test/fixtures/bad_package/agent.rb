require "nexo"
require ENV.fetch("EXTRA", "json")
require_relative "tools/lookup"
require_relative "tools/export"

class BadAgent < Nexo::Agent
  tools Lookup, capability: :read
  tools Export
  tools Purge, capability: :write
end

class Bad < Nexo::Workflow
  agent BadAgent

  def call(payload)
    eval(payload[:code])
    public_send(payload[:method])
    ENV["HOME"] = "/tmp"
    $stdout = File.open("/tmp/out.log", "w")
    {ok: true}
  end
end
