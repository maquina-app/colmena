# frozen_string_literal: true

require "test_helper"
require "colmena/fd_chmod"

class FdChmodTest < Minitest::Test
  # A path-based chmod that the sandbox refuses, as Landlock does.
  Refused = Module.new { def chmod(*) = raise(Errno::EPERM) }

  def test_a_refused_chmod_is_retried_on_the_open_file
    Dir.mktmpdir("fd-chmod") do |dir|
      paths = %w[rake rackup].map { File.join(dir, it).tap { File.write(it, "#!/bin/sh\n") } }
      file = Object.new.extend(Refused).extend(Colmena::FdChmod)

      assert_equal 2, file.chmod(0o755, *paths)
      assert_equal [0o755, 0o755], paths.map { File.stat(it).mode & 0o777 }
    end
  end

  def test_file_chmod_still_works_with_the_shim_loaded
    Dir.mktmpdir("fd-chmod") do |dir|
      path = File.join(dir, "x").tap { File.write(it, "") }

      assert_equal 1, File.chmod(0o640, path)
      assert_equal 0o640, File.stat(path).mode & 0o777
    end
  end
end
