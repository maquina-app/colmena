# frozen_string_literal: true

require "test_helper"

class WorkerBootTest < Minitest::Test
  include ColmenaRuntimeTest

  def test_refuses_wrong_ruby
    Dir.mktmpdir("colmena-worker") do |dir|
      out, _err, status = Open3.capture3(worker_env, RbConfig.ruby, "-I#{ROOT}/lib", EXE,
        "--socket", File.join(dir, "w.sock"), "--app", FIXTURE, "--assume-ruby", "3.4.1")

      assert_equal 78, status.exitstatus
      assert_equal({"type" => "error", "message" => "Ruby 3.4.1 is not supported (needs >= 4.0, < 4.2)"}, JSON.parse(out.lines.last))
      refute File.exist?(File.join(dir, "w.sock"))
    end
  end

  def test_checks_nexo_range
    assert_nil Colmena::Worker::Boot.check(ruby: "4.1.2", nexo: "0.17.4")
    assert_equal "nexo_ai 0.16.2 is not supported (needs ~> 0.17)", Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: "0.16.2")
    refute_nil Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: "1.0.0")
    assert_equal "nexo_ai is not in the package bundle", Colmena::Worker::Boot.check(ruby: "4.0.1", nexo: nil)
    assert_match(/Ruby 4.2.0 is not supported/, Colmena::Worker::Boot.check(ruby: "4.2.0", nexo: "0.17.0"))
  end
end
