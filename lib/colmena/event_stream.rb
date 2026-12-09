# frozen_string_literal: true

require_relative "broadcaster"

module Colmena
  # A Rack 3 streaming body (responds to call(stream)) that speaks Server-Sent Events: one
  # `data:` event per frame (a <turbo-stream> element). It subscribes to `channel` first, then
  # writes the snapshot, so nothing published in between is lost (frames replace, so repeats are
  # harmless). Each message becomes frames through `update`; with no message for `heartbeat`
  # seconds it writes a comment and asks `update` with nil (re-reading state). Closes when the
  # snapshot or an update says it is done, when the client goes away, when `alive` answers false
  # (asked at least every `heartbeat` seconds, busy or not: the session was signed out, expired or
  # lost the role), or after `lifetime` seconds: the browser then reconnects, and that request goes
  # through sign-in again. With
  # `throttle`, messages are answered at most once per that many seconds: the ones that arrive
  # meanwhile are folded into the next update (the runs list refreshes, it doesn't append).
  class EventStream
    HEARTBEAT = 15
    LIFETIME = 600
    CLIENT_GONE = [Errno::EPIPE, Errno::ECONNRESET, IOError].freeze

    # snapshot: -> { [frames, done] }; update: ->(message_or_nil) { [frames, done] }; alive: -> { bool }.
    def initialize(channel, snapshot:, update:, alive:, broadcaster: Broadcaster, heartbeat: HEARTBEAT, lifetime: LIFETIME, throttle: nil)
      @channel = channel
      @alive = alive
      @snapshot = snapshot
      @update = update
      @broadcaster = broadcaster
      @heartbeat = heartbeat
      @lifetime = lifetime
      @throttle = throttle
    end

    def call(stream)
      closes_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @lifetime
      checks_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @heartbeat
      queue = @broadcaster.subscribe(@channel)
      frames, done = @snapshot.call
      write(stream, frames)
      until done || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= closes_at
        message = queue.pop(timeout: @heartbeat)
        if message.nil? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= checks_at
          break unless @alive.call

          checks_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @heartbeat
        end
        stream.write(": keep-alive\n\n") if message.nil?
        message = fold(queue, message) if @throttle && message
        frames, done = @update.call(message)
        write(stream, frames)
      end
    rescue *CLIENT_GONE
      nil
    ensure
      @broadcaster.unsubscribe(@channel, queue) if queue
      stream.close
    end

    # "data: <line>" for every line of the frame, then a blank line. SSE also ends a line at a
    # lone CR, so a CR inside escaped text must not start a field of its own.
    def self.event(frame) = "#{frame.to_s.split(/\r\n|\r|\n/).map { "data: #{it}" }.join("\n")}\n\n"

    private

    # Waits out the throttle since the last answered message, then takes whatever else queued up.
    def fold(queue, message)
      wait = @answered.to_f + @throttle - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      sleep wait if wait.positive?
      while (later = queue.pop(timeout: 0))
        message = later
      end
      @answered = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      message
    end

    def write(stream, frames) = frames.each { stream.write(self.class.event(it)) }
  end
end
