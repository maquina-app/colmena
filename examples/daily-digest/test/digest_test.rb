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

  def test_each_run_saves_the_digest_as_markdown_and_json
    RubyLLM::Test.stub_response("A quiet day.")

    result = DailyDigest.run({repo: "rails/rails"}).result

    type, markdown = Colmena.outputs.fetch("digest.md")
    assert_equal "text/markdown", type
    assert_includes markdown, "# rails/rails"
    assert_includes markdown, "A quiet day."
    type, json = Colmena.outputs.fetch("digest.json")
    assert_equal "application/json", type
    assert_equal result, JSON.parse(json)
  end

  def test_the_model_reads_the_focus_and_is_given_a_new_one_only_when_the_input_has_one
    2.times { RubyLLM::Test.stub_response("A quiet day.") }

    DailyDigest.run({repo: "rails/rails"})
    DailyDigest.run({repo: "rails/rails", focus: "Active Record encryption"})

    first, second = RubyLLM::Test.requests.map { it[:messages].find { |message| message.role == :user }.content.to_s }
    assert_includes first, "Focus key: focus.rails.rails"
    refute_includes first, "New focus"
    assert_includes second, "New focus from the team: Active Record encryption"
  end

  def test_the_agent_offers_recall_and_remember_beside_repo_activity
    offered = DailyDigestAgent.new.chat.tools.keys.map(&:to_s)
    %w[recall remember repo_activity].each { assert_includes offered, it }
  end

  def test_the_window_is_a_checkpoint_so_a_resumed_run_asks_the_same_prompt
    RubyLLM::Test.stub_response("A quiet day.")

    run = DailyDigest.run({repo: "rails/rails"})

    assert_equal run.result.slice("since", "until"), run.state["window"]
  end
end
