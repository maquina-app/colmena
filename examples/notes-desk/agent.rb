require "nexo"
require_relative "tools/list_notes"
require_relative "tools/save_note"

# Reads the team's notes and drafts a new one; saving it waits for a person.
class NotesDeskAgent < Nexo::Agent
  model ENV.fetch("NEXO_MODEL", nil) # nil: the model bound in Colmena
  permissions :approve # write tools are offered and wait for a person; the default :read_only drops them
  instructions <<~TEXT
    You keep the team's notes. First call list_notes to avoid duplicates, then call
    save_note once with a short title and one paragraph. Reply with one sentence.
  TEXT
  tools ListNotes, capability: :read
  tools SaveNote, capability: :write
end

# The entry point Colmena runs: one finite job per trigger.
class NotesDesk < Nexo::Workflow
  agent NotesDeskAgent

  def call(payload)
    reply = run_agent("Write a note about: #{payload[:text]}")
    {reply: reply.content}
  end
end
