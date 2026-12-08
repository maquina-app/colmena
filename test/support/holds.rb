# frozen_string_literal: true

# Held runs for the Inbox tests, built per test inside its rolled-back transaction rather than
# as YAML fixtures: a suite-wide suspended run would join every count of in-worker runs
# (Supervisors#recover, Supervisors.wanted, the runs list). runs(:held_refund) and friends.
module Holds
  HELD = {
    held_refund: {"awaiting" => "approval", "tool" => "stripe.refunds.create", "capability" => "pay", "key" => "pay:refund", "pending" => 1,
                  "args" => {"payment_intent" => "pi_3QxR8f81", "amount" => 125_000, "currency" => "mxn", "customer" => "Cafetería La Parroquia", "reason" => "duplicate"}},
    held_reply: {"awaiting" => "approval", "tool" => "reply_to_ticket", "capability" => "write", "key" => "write:reply", "pending" => 1,
                 "args" => {"ticket_id" => 4821, "to" => "Laura Gómez", "subject" => "Re: La exportación a CSV falla", "body" => "Hola Laura,\n\nYa lo corregimos en la 3.2.1."}},
    held_mcp: {"awaiting" => "approval", "tool" => "linear.create_comment", "capability" => "mcp", "key" => "mcp:linear.create_comment:9f2", "pending" => 1,
               "args" => {"issue" => "LIN-4821", "comment" => {"text" => "Fixed in 3.2.1"}}},
    question_digest: {"awaiting" => "input", "tool" => "ask_team", "key" => "ask_team:1", "message" => "¿Qué repositorios incluyo en el resumen semanal?"},
    held_remember: {"awaiting" => "approval", "tool" => "remember", "capability" => "write", "key" => "write:remember", "pending" => 1,
                    "args" => {"key" => "customer.42.language", "value" => "Prefiere español.\n\nEscribir a laura@example.com"}},
    held_forget: {"awaiting" => "approval", "tool" => "forget", "capability" => "write", "key" => "write:forget", "pending" => 1,
                  "args" => {"key" => "customer.42.language"}},
    held_remember_keyless: {"awaiting" => "approval", "tool" => "remember", "capability" => "write", "key" => "write:remember", "pending" => 1,
                            "args" => {"value" => "Prefiere español"}}
  }.freeze

  def runs(label)
    (@runs ||= {})[label] ||= build_hold(label)
  end

  private

  def build_hold(label)
    version = package_versions(:triage_140)
    minutes = HELD.keys.index(label) * 10 + 5
    held_at = Time.current - minutes * 60
    run = Run.create!(package_id: version.package_id, package_version: version, status: "suspended", source: "manual",
      started_by: users(:maintainer), payload: {}, started_at: held_at - 60, held_at:)
    run.events.create!(kind: "started", payload: {"version" => version.version}, occurred_at: held_at - 60)
    run.events.create!(kind: "tool", payload: {"name" => "search_tickets", "ok" => true, "summary" => "Buscó tickets parecidos y encontró 3"}, occurred_at: held_at - 30)
    run.events.create!(kind: "held", payload: HELD.fetch(label), occurred_at: held_at)
    run
  end
end
