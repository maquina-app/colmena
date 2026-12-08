require_relative "test_helper"

class DailyDigestTest < Minitest::Test
  def test_each_digest_starts_where_the_last_one_ended
    2.times { RubyLLM::Test.stub_response("A quiet day.") }

    first = DailyDigest.run({repo: "rails/rails"})
    second = DailyDigest.run({repo: "rails/rails"})

    assert_equal "done", first.status
    assert_equal "A quiet day.", first.result["digest"]
    assert_in_delta Time.now.utc - 24 * 60 * 60, Time.iso8601(first.result["since"]), 5
    assert_equal first.result["until"], second.result["since"]
    assert_equal second.result["until"], Colmena.memory.get("since.rails.rails")
  end

  def test_each_repository_keeps_its_own_since
    2.times { RubyLLM::Test.stub_response("A quiet day.") }

    DailyDigest.run({repo: "rails/rails"})
    DailyDigest.run({repo: "ruby/ruby"})

    assert_equal %w[since.rails.rails since.ruby.ruby], Colmena.memory.keys
  end
end
