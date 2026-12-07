# A read tool: runs without asking anyone.
class ListNotes < Colmena::Tool
  description "List the titles of the notes the team already has."
  parameter :query, type: :string, description: "Words to look for, or an empty string for all"

  NOTES = ["Deploy checklist", "On-call rotation", "Release notes for 0.17"].freeze

  def execute(query:)
    found = NOTES.select { query.to_s.empty? || it.downcase.include?(query.downcase) }
    found.empty? ? "No notes match." : found.join("\n")
  end
end
