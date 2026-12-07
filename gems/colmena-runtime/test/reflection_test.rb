# frozen_string_literal: true

require "test_helper"

# What Reflection reports as dropped is what nexo_ai 0.17 leaves out of the model's tool schema:
# each agent class below is asked through Nexo's own Permissions#never_allows?.
class ReflectionTest < Minitest::Test
  class SaveNote < RubyLLM::Tool
    description "Saves a note."
  end

  class Charge < RubyLLM::Tool
    description "Charges a card."
  end

  def agent(&block) = Class.new(Nexo::Agent, &block)

  def test_read_only_drops_write_and_fetch_but_not_pay
    reader = agent do
      tools SaveNote, capability: :write
      tools Charge, capability: :pay
      fetch_allow "api.example.mx"
    end

    assert_equal "read_only", Colmena::Worker::Reflection.describe(reader)[:permissions]
    assert_equal %w[write fetch], Colmena::Worker::Reflection.dropped(reader)
  end

  def test_approve_and_auto_drop_nothing
    %i[approve auto ask].each do |mode|
      writer = agent do
        permissions mode
        tools SaveNote, capability: :write
        fetch_allow "api.example.mx"
      end

      assert_equal [], Colmena::Worker::Reflection.dropped(writer), mode
    end
  end

  def test_a_prebuilt_gate_answers_for_its_own_allow_list
    writer = agent do
      permissions Nexo::Permissions.new(mode: :read_only, allow: %i[read glob write])
      tools SaveNote, capability: :write
      fetch_allow "api.example.mx"
    end

    assert_equal %w[fetch], Colmena::Worker::Reflection.dropped(writer)
  end

  def test_fetch_counts_only_with_hosts
    assert_equal [], Colmena::Worker::Reflection.dropped(agent { tools SaveNote })
  end
end
