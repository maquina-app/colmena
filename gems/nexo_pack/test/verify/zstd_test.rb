# frozen_string_literal: true

require "test_helper"

# API pin: zstd-ruby 2.0 streaming decompression; a small input slice bounds
# what one call can produce, so a running cap stops a bomb early.
class ZstdVerifyTest < Minitest::Test
  def test_streaming_decompress_with_a_cap
    bomb = Zstd.compress("\0" * (20 * 1024 * 1024), level: 19)
    stream = Zstd::StreamingDecompress.new
    total = 0
    largest = 0
    bomb.bytes.each_slice(NexoPack::Archive::SLICE) do |slice|
      output = stream.decompress(slice.pack("C*"))
      largest = [largest, output.bytesize].max
      total += output.bytesize
      break if total > 1024 * 1024
    end

    assert_operator total, :>, 1024 * 1024
    assert_operator largest, :<=, 16 * 1024 * 1024
  end
end
