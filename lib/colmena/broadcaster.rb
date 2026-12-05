# frozen_string_literal: true

module Colmena
  # In-memory publish/subscribe for live pages, inside the one Falcon process: intake steps on
  # "package_version:<id>", refreshes on "agents" (no page listens to it yet). Each subscriber
  # gets its own Thread::Queue, whose pop blocks only the waiting fiber under the reactor's scheduler. Nothing is persisted:
  # a page that connects late reads the current state from the database first.
  class Broadcaster
    def self.default = @default ||= new

    def self.publish(...) = default.publish(...)

    def self.subscribe(...) = default.subscribe(...)

    def self.unsubscribe(...) = default.unsubscribe(...)

    def initialize
      @queues = Hash.new { |hash, channel| hash[channel] = [] }
    end

    # Hands message to every current subscriber of channel. Returns how many got it.
    def publish(channel, message)
      queues = @queues.fetch(channel.to_s, [])
      queues.each { it << message }
      queues.size
    end

    # A queue that receives channel's messages from now on; pop it (with timeout:) to wait.
    def subscribe(channel)
      Thread::Queue.new.tap { @queues[channel.to_s] << it }
    end

    def unsubscribe(channel, queue)
      queues = @queues[channel.to_s]
      queues.delete(queue)
      @queues.delete(channel.to_s) if queues.empty?
      queue.close
    end
  end
end
