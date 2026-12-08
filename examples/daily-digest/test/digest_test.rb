require_relative "test_helper"

class DailyDigestTest < Minitest::Test
  def test_each_digest_starts_where_the_last_one_ended
    2.times { RubyLLM::Test.stub_response("A quiet day.") }

    first = DailyDigest.run({})
    second = DailyDigest.run({})

    assert_equal "done", first.status
    assert_nil first.result["since"]
    assert_equal "A quiet day.", first.result["digest"]
    assert_equal first.result["until"], second.result["since"]
    assert_equal second.result["until"], Colmena.memory.get("last_seen_at")
  end
end
