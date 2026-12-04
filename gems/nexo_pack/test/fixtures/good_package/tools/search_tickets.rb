class SearchTickets < Colmena::Tool
  description "Finds past tickets similar to a query."
  parameter :query, type: :string

  def execute(query:)
    res = ctx.http("docs.rutanorte.mx").get("/search", params: {q: query})
    res.ok? ? res.json : {error: res.error}
  end
end
