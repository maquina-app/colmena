# frozen_string_literal: true

module Colmena
  # A Console output that drops one warning: Async's "Task may have ended with unhandled
  # exception." when the exception is a browser that went away (EPIPE or ECONNRESET, directly
  # or as the cause of Protocol::HTTP::RemoteError). Falcon's HTTP/1 server raises it when it
  # writes the end of a streamed response, such as the Inbox count stream, to a closed tab;
  # nothing failed, but the backtrace reads like a crash. Every other message passes through.
  # Installed by config/console.rb.
  class QuietHangups
    MESSAGE = "Task may have ended with unhandled exception."
    HANGUPS = [Errno::EPIPE, Errno::ECONNRESET].freeze

    def initialize(output)
      @output = output
    end

    def self.hangup?(error)
      [error, error&.cause].any? { |e| HANGUPS.any? { e.is_a?(it) } }
    end

    # Console's logger turns `exception:` into `event:` (a Console::Event::Failure) before any
    # output sees it, so the error is read from either.
    def call(subject, *arguments, **options, &block)
      error = options[:exception] || (options[:event].exception if options[:event].respond_to?(:exception))
      return if arguments.first == MESSAGE && self.class.hangup?(error)

      @output.call(subject, *arguments, **options, &block)
    end

    # Anything else an output answers (Console asks some outputs for more) goes to the wrapped one.
    def method_missing(name, ...) = @output.respond_to?(name) ? @output.public_send(name, ...) : super

    def respond_to_missing?(name, include_private = false) = @output.respond_to?(name, include_private) || super
  end
end
