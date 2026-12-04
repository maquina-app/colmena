# frozen_string_literal: true

require "test_helper"

class PackTest < Minitest::Test
  include NexoPackTest

  def test_pack_is_deterministic
    with_fixture("good_package") do |dir|
      status, out, = nexo_pack("pack", dir)
      assert_equal 0, status
      first = out[/sha256 (\h{64})/, 1]
      assert_match(/\Asupport-triage-1\.5\.0\.nexo  \d+  sha256 \h{64}\n\z/, out)

      FileUtils.touch(Dir.glob(File.join(dir, "**/*")), mtime: Time.now + 60)
      second = nexo_pack("pack", dir)[1][/sha256 (\h{64})/, 1]

      assert_equal first, second
      assert_equal first, Digest::SHA256.file(File.join(dir, "support-triage-1.5.0.nexo")).hexdigest
    end
  end

  def test_blocking_findings_write_nothing
    with_fixture("bad_package") do |dir|
      status, out, = nexo_pack("pack", dir)

      assert_equal 1, status
      assert_match(/— not packable$/, out)
      assert_empty Dir.glob(File.join(dir, "*.nexo"))
    end
  end

  def test_out_and_executable_mode
    with_fixture("good_package") do |dir|
      File.write(File.join(dir, "run.rb"), "puts :ok\n")
      File.chmod(0o775, File.join(dir, "run.rb"))
      Dir.mktmpdir do |tmp|
        out = File.join(tmp, "dist")
        assert_equal 0, nexo_pack("pack", dir, "--out", "#{out}/").first
        Dir.mktmpdir do |into|
          NexoPack::Archive.unpack(File.join(out, "support-triage-1.5.0.nexo"), into:)
          assert_equal 0o755, File.stat(File.join(into, "run.rb")).mode & 0o777
          assert_equal 0o644, File.stat(File.join(into, "agent.rb")).mode & 0o777
        end
      end
    end
  end
end
