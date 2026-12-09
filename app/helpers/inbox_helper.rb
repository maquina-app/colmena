# frozen_string_literal: true

require "active_support/number_helper"
require "json"

# Words for the Inbox: a hold's title, why it waits, what the agent did before it and the effect
# the decider sees (an amount, a message, an answer field or the plain arguments).
module InboxHelper
  # Approve and Approve always wait this long in the browser before sending, with an undo.
  UNDO_SECONDS = 5
  # Capabilities with their own "why it waits" line; anything else reads as a tool.
  WHY = %w[write pay shell fetch mcp tool].freeze
  # Colmena's memory write tools: intake reserves their names and fixes them to write, so a write
  # hold by one of these names is a memory change.
  MEMORY_TOOLS = AgentMemory::TOOLS.select { |_, capability| capability == "write" }.keys.freeze
  BEFORE = 3
  ARG_TEXT = 200
  RECIPIENT_KEYS = %w[customer recipient to].freeze
  BODY_KEYS = %w[body message text].freeze
  # Currencies Stripe counts in whole units, not cents (stripe.com/docs/currencies#zero-decimal).
  ZERO_DECIMAL = %w[BIF CLP DJF GNF JPY KMF KRW MGA PYG RWF UGX VND VUV XAF XOF XPF].freeze

  Effect = Data.define(:kind, :values)

  def hold_data(hold) = hold&.data.to_h

  def question?(hold) = hold_data(hold)["awaiting"] == "input"

  # What the call does, in plain words: "Enviar un mensaje a Laura Gómez", "Mover 1,250.00 MXN a
  # Cafetería La Parroquia", "Guardar “cursor” en la memoria", else "Usar reply_to_ticket"; or the
  # question itself. Recipients, amounts, memory keys and questions carry real values, so only
  # someone who decides reads them; everyone else sees the tool, or that a question waits.
  def hold_title(hold)
    data = hold_data(hold)
    return t("inbox.decision.#{data["tool"]}", key: data["args"]["key"]) if memory_hold?(hold) && can?(:decide)
    return (can?(:decide) && data["message"].to_s.presence) || t("inbox.decision.question") if question?(hold)

    (can?(:decide) && effect_title(hold_effect(hold))) || t("inbox.decision.use", tool: data["tool"].to_s)
  end

  def hold_why(hold)
    return t("inbox.why.input") if question?(hold)
    return t("inbox.why.memory") if memory_hold?(hold)

    capability = hold_data(hold)["capability"].to_s
    t("inbox.why.#{WHY.include?(capability) ? capability : "tool"}")
  end

  # The muted note at the right of the decision bar.
  def hold_note(hold)
    data = hold_data(hold)
    return t("inbox.bar.question_note") if question?(hold)
    return t("inbox.bar.pay_note") if data["capability"] == "pay"
    return t("inbox.bar.mcp_note", tool: data["tool"].to_s) if data["capability"] == "mcp"

    t("inbox.bar.approval_note")
  end

  def approve_always?(hold) = !question?(hold) && hold_data(hold)["capability"] == "mcp"

  # The summaries of the last BEFORE tool steps before the hold, oldest first.
  def hold_before(run, hold)
    RunEvent.where(run_id: run.id, kind: "tool").where(RunEvent.arel_table[:id].lt(hold.id)).reorder(id: :desc).limit(BEFORE)
      .to_a.reverse.map { it.data["summary"].to_s.presence || t("runs.events.tool", name: it.data["name"].to_s) }
  end

  # What the call would do, picked by argument names.
  def hold_effect(hold)
    data = hold_data(hold)
    return Effect.new(:answer, {"hint" => data["message"].to_s.match?(%r{https?://})}) if question?(hold)

    args = data["args"]
    return Effect.new(:generic, {}) unless args.is_a?(Hash)
    return Effect.new(:memory, {"op" => data["tool"], "key" => args["key"], "value" => text_value(args["value"])}) if memory_hold?(hold)
    return Effect.new(:amount, amount_values(args)) if amount?(data["capability"], args)

    body = BODY_KEYS.map { args[it] }.find { it.is_a?(String) }
    return Effect.new(:message, {"to" => text_arg(args, "to", "recipient", "email"), "subject" => text_arg(args, "subject"), "body" => body}) if body

    Effect.new(:generic, args.to_h { |key, value| [key.to_s, arg_text(value)] })
  end

  def paragraphs(text) = text.to_s.split(/\n\s*\n/).map(&:strip).reject(&:empty?)

  def pretty_args(args) = JSON.pretty_generate(args)

  private

  def effect_title(effect)
    values = effect.values
    case effect.kind
    when :message then values["to"] ? t("inbox.decision.send_to", to: values["to"]) : t("inbox.decision.send")
    when :amount then values["recipient"] ? t("inbox.decision.move_to", figure: values["figure"], recipient: values["recipient"]) : t("inbox.decision.move", figure: values["figure"])
    end
  end

  # A held remember or forget with the key it changes (a hold without a String key reads as any
  # other tool).
  def memory_hold?(hold)
    data = hold_data(hold)
    !question?(hold) && data["capability"] == "write" && MEMORY_TOOLS.include?(data["tool"]) &&
      data["args"].is_a?(Hash) && data["args"]["key"].is_a?(String)
  end

  def text_value(value) = (value.nil? || value.is_a?(String)) ? value : JSON.generate(value)

  def amount?(capability, args)
    capability == "pay" && args["amount"].is_a?(Integer) && args["currency"].is_a?(String) && args["currency"].match?(/\A[A-Za-z]{3}\z/)
  end

  # "1,250.00 MXN" (no symbol: it would guess wrong for most currencies; "1,000 JPY" for a
  # zero-decimal currency) and who it goes to.
  def amount_values(args)
    currency = args["currency"].upcase
    whole = ZERO_DECIMAL.include?(currency)
    figure = ActiveSupport::NumberHelper.number_to_rounded(whole ? args["amount"] : args["amount"] / 100.0, precision: whole ? 0 : 2,
      delimiter: t("inbox.number.delimiter"), separator: t("inbox.number.separator"))
    {"figure" => "#{figure} #{currency}", "recipient" => text_arg(args, *RECIPIENT_KEYS)}
  end

  def text_arg(args, *keys) = keys.map { args[it] }.find { it.is_a?(String) && !it.empty? }

  # A String as it is; a one-key object holding a String ({"text" => "Fixed in 3.2.1"}) as that
  # String; anything else as JSON. Cut at ARG_TEXT.
  def arg_text(value)
    value = value.values.first if value.is_a?(Hash) && value.size == 1 && value.values.first.is_a?(String)
    text = value.is_a?(String) ? value : JSON.generate(value)
    (text.size > ARG_TEXT) ? "#{text[0, ARG_TEXT]}…" : text
  end
end
