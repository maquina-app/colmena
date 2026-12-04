class Lookup < Colmena::Tool
  def execute(host:)
    ctx.http("api.example.com").get("/")
    ctx.http("other.example.com").get("/")
    ctx.http(host).get("/")
  end
end
