# frozen_string_literal: true

require "test_helper"

class CellTest < ColmenaTest
  test "the child leads its own process group and keeps its temp files in the cell's home" do
    script = <<~RUBY
      require "json"
      facts = {"tmpdir" => File.realpath(ENV.fetch("TMPDIR")) == Dir.pwd, "leader" => Process.getpgrp == Process.pid, "keys" => ENV.keys.grep(/COLMENA/)}
      puts JSON.generate({"manifest" => nil, "findings" => [facts]})
    RUBY

    result = Intake::Cell.new(command: [RbConfig.ruby, "-e", script]).call("ignored.nexo")

    assert_equal [{"tmpdir" => true, "leader" => true, "keys" => []}], result.findings
  end
end
