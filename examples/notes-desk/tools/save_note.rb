# A write tool: Colmena holds every call for a person to approve.
class SaveNote < Colmena::Tool
  description "Save a short note for the team. Use it once per request with the final text."
  parameter :title, type: :string, description: "A title of at most eight words"
  parameter :body, type: :string, description: "The note itself, one paragraph"

  def execute(title:, body:)
    "Saved the note \"#{title}\" (#{body.length} characters)."
  end
end
