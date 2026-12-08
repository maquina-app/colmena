# frozen_string_literal: true

require "test_helper"
require "console"
require_relative "../../lib/colmena/quiet_hangups"

class QuietHangupsTest < Minitest::Test
  Recorder = Struct.new(:calls) do
    def call(subject, *arguments, **options) = calls << [subject, arguments, options]
  end

  def setup
    @recorder = Recorder.new([])
    @output = Colmena::QuietHangups.new(@recorder)
  end

  def test_drops_the_task_warning_for_a_client_that_went_away
    @output.call(:task, Colmena::QuietHangups::MESSAGE, exception: Errno::EPIPE.new)
    @output.call(:task, Colmena::QuietHangups::MESSAGE, exception: Errno::ECONNRESET.new)
    @output.call(:task, Colmena::QuietHangups::MESSAGE, exception: wrapped(Errno::EPIPE.new))

    assert_empty @recorder.calls
  end

  def test_keeps_the_task_warning_for_any_other_error
    @output.call(:task, Colmena::QuietHangups::MESSAGE, exception: RuntimeError.new("boom"))
    @output.call(:task, Colmena::QuietHangups::MESSAGE, exception: wrapped(RuntimeError.new("boom")))
    @output.call(:task, Colmena::QuietHangups::MESSAGE)

    assert_equal 3, @recorder.calls.size
  end

  def test_keeps_other_messages_even_with_a_hangup
    @output.call(:task, "something else", exception: Errno::EPIPE.new)

    assert_equal [["something else"]], @recorder.calls.map { it[1] }
  end

  def test_drops_it_through_a_real_console_logger
    io = StringIO.new
    logger = Console::Logger.new(Colmena::QuietHangups.new(Console::Output::Serialized.new(io)))

    logger.warn(:task, Colmena::QuietHangups::MESSAGE, exception: wrapped(Errno::EPIPE.new))
    assert_empty io.string

    logger.warn(:task, Colmena::QuietHangups::MESSAGE, exception: RuntimeError.new("boom"))
    assert_includes io.string, "boom"
  end

  def test_config_console_wraps_the_default_output
    config = Console::Config.load(Colmena.root.join("config/console.rb").to_s)

    assert_instance_of Colmena::QuietHangups, config.make_output(StringIO.new, {})
  end

  private

  # An error raised while rescuing `cause`, as Protocol::HTTP::RemoteError wraps EPIPE.
  def wrapped(cause)
    raise cause
  rescue
    begin
      raise IOError, "Remote connection closed during flush!"
    rescue IOError => error
      error
    end
  end
end
