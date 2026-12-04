# frozen_string_literal: true

require "test_helper"

# API pin: RuboCop as a library, Prism-parsed, running only the Nexo/ cops.
class RubocopVerifyTest < Minitest::Test
  def test_nexo_department_runs_on_parser_prism
    source = RuboCop::ProcessedSource.new("x = 1\nsystem('ls')\n", 4.0, "a.rb", parser_engine: :parser_prism)
    team = RuboCop::Cop::Team.mobilize(NexoPack::Stages::Cops.registry, NexoPack::Stages::Cops.config, raise_error: true)

    assert_equal :parser_prism, source.parser_engine
    offenses = team.investigate(source).offenses
    assert_equal [["Nexo/NoShell", 2]], offenses.map { [it.cop_name, it.line] }
  end
end
