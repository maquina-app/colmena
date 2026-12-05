# frozen_string_literal: true

require "test_helper"

# API pin: the Prism nodes Facts reads (prism 2.1).
class PrismVerifyTest < Minitest::Test
  def test_call_and_constant_nodes
    program = Prism.parse(%(Open3.capture2("ls")\nNet::HTTP.get(uri))).value
    call = program.statements.body.first

    assert_kind_of Prism::CallNode, call
    assert_equal :capture2, call.name
    assert_equal :Open3, call.receiver.name
    assert_equal "ls", call.arguments.arguments.first.unescaped
    assert_equal "Net::HTTP", program.statements.body.last.receiver.full_name
    assert_equal 2, program.statements.body.last.location.start_line
  end

  def test_syntax_errors_are_results_not_exceptions
    result = Prism.parse("def (")

    refute result.success?
    assert_equal 1, result.errors.first.location.start_line
  end
end
