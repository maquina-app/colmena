# frozen_string_literal: true

require "test_helper"

class ArchiveTest < Minitest::Test
  include NexoPackTest

  def test_round_trip
    with_fixture("good_package") do |dir|
      result = NexoPack::Pack.call(dir)
      Dir.mktmpdir do |into|
        written = NexoPack::Archive.unpack(result.path, into:)

        files = NexoPack::Tree.files(dir)
        assert_equal files, written.sort
        files.each { assert_equal File.binread(File.join(dir, it)), File.binread(File.join(into, it)), it }
      end
    end
  end

  def test_refuses_traversal_and_symlink_entries
    {"../evil.rb" => ["path", "0"], "/etc/evil.rb" => ["path", "0"], "link.rb" => ["symlink", "2"], "hard.rb" => ["symlink", "1"],
     "dev" => ["symlink", "3"], "tmp/hidden.rb" => ["path", "0"], "log/x/y.rb" => ["path", "0"], "#{"a" * 155}/#{"b" * 100}" => ["path", "0"]}.each do |name, (category, type)|
      refused = unpack_refused(tar([[name, "x", type]]))
      assert_equal ["s0", category, "critical"], [refused.finding.stage, refused.finding.category, refused.finding.severity], name
    end
  end

  # unpack_refused also asserts the into dir is empty afterwards.
  def test_refuses_bomb_and_leaves_nothing
    big = "\0" * (NexoPack::Limits::UNPACKED_BYTES + 1024)
    refused = unpack_refused(tar([["ok.rb", "puts 1\n", "0"], ["bomb.txt", big, "0"]]))

    assert_equal "size", refused.finding.category
  end

  def test_refuses_too_many_entries_and_a_non_empty_target
    entries = Array.new(NexoPack::Limits::MAX_FILES + 1) { ["f#{it}.rb", "", "0"] }
    assert_equal "size", unpack_refused(tar(entries)).finding.category

    Dir.mktmpdir do |into|
      File.write(File.join(into, "x"), "")
      assert_raises(NexoPack::Archive::Refused) { NexoPack::Archive.unpack(write_nexo(tar([["a.rb", "", "0"]])), into:) }
    end
  end

  def test_refuses_a_size_that_is_not_plain_octal
    entry = tar([["a.txt", "", "0"]])
    entry[124, 12] = "-0001000\0".ljust(12, "\0")
    entry[148, 8] = format("%06o\0 ", (entry[0, 148] + " " * 8 + entry[156, 356]).sum(0))

    assert_equal "The package has a corrupt tar header", unpack_refused(entry).finding.message
  end

  def test_refuses_control_characters_and_prints_them_escaped
    refused = unpack_refused(tar([["evil\e[2J\n.rb", "", "0"]]))

    assert_equal "path", refused.finding.category
    assert_equal "evil\\e[2J\\n.rb", refused.finding.path
    refute_match(/[[:cntrl:]]/, refused.finding.message)
  end

  def test_refuses_a_package_without_its_end_blocks
    assert_equal "The package is truncated", unpack_refused(tar([["a.rb", "puts 1\n", "0"]]).delete_suffix("\0" * 1024)).finding.message
  end

  def test_an_unexpected_error_names_its_class_never_a_server_path
    Dir.mktmpdir do |into|
      error = assert_raises(NexoPack::Archive::Refused) { NexoPack::Archive.unpack(write_nexo(tar([["x", "", "0"], ["x", "", "5"]])), into:) }

      assert_equal "The package is not a valid .nexo (Errno::EEXIST)", error.message
      refute_includes error.message, into
    end
  end

  private

  def unpack_refused(tar_bytes)
    Dir.mktmpdir do |into|
      error = assert_raises(NexoPack::Archive::Refused) { NexoPack::Archive.unpack(write_nexo(tar_bytes), into:) }
      assert_empty Dir.children(into)
      error
    end
  end

  def write_nexo(tar_bytes)
    file = File.join(Dir.mktmpdir, "t.nexo")
    File.binwrite(file, Zstd.compress(tar_bytes, level: 3))
    file
  end

  # Hand-built ustar entries: [name, content, typeflag].
  def tar(entries)
    entries.map { |name, content, type|
      prefix, short = (name.bytesize > 100) ? [name[0, name.rindex("/")], name[(name.rindex("/") + 1)..]] : ["", name]
      header = [short, "0000644\0", "0000000\0", "0000000\0", format("%011o\0", content.bytesize), "00000000000\0", " " * 8, type,
        (type == "0") ? "" : "/etc/passwd", "ustar\0", "00", "", "", "", "", prefix, ""].pack("a100a8a8a8a12a12a8aa100a6a2a32a32a8a8a155a12")
      header[148, 8] = format("%06o\0 ", header.sum(0))
      header + content.b + "\0" * ((512 - content.bytesize % 512) % 512)
    }.join + "\0" * 1024
  end
end
