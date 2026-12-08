# Example packages

Small `.nexo` packages to try Colmena with. Each one lints clean and passes intake.

| Package | What it shows |
| --- | --- |
| `hello` | The smallest package: one workflow, one agent, no tools. Run it from the agent page with `{"text": "…"}`. |
| `notes-desk` | A read tool that runs on its own (`list_notes`) and a write tool that waits for a person in the Inbox (`save_note`). Pair it with a webhook trigger to see an untrusted run. |
| `daily-digest` | Memory between runs plus a tool that reads the web: given `{"repo": "owner/name"}`, a read tool (`repo_activity`) lists the public GitHub repository's commits, issues and pull requests through `ctx.http("api.github.com")` since the last finished run, which the workflow keeps per repository in `Colmena.memory`, and the model writes a one-paragraph digest, saved as `digest.md` and `digest.json` with `Colmena.output`. An optional `"focus"` in the input is kept for later runs with the `remember` memory tool (a person approves it in the Inbox) and read back with `recall`. Give it a schedule trigger with that input: each run's `since` is the last finished run's `until`. |

The Gemfiles leave out `colmena-runtime` (not on rubygems; the worker loads it), and each `test/test_helper.rb` defines a stand-in `Colmena::Tool` (`daily-digest` adds a fake `ctx.http`, a Hash-backed `Colmena.memory` with `recall`/`remember`, and `Colmena.output`), as `nexo-pack new` generates them. Pack one from this directory (`nexo_pack` isn't published yet, so run it from the repo; `gems/nexo_pack/README.md` shows how to install it):

    cd gems/nexo_pack
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack lint ../../examples/notes-desk
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack pack ../../examples/notes-desk --out /tmp/notes-desk.nexo

Then upload the file from Agents, Upload package, bind a model provider on the agent's Connections tab, approve it on Findings and activate it on Versions. Both packages install and run on macOS (Seatbelt) and in the Docker image (Landlock).

## Known gaps (December 2026)

- An agent with a write tool needs `permissions :approve`: Nexo's default, `:read_only`, leaves gated write tools out of the model's schema, so the model never sees `save_note` and nothing reaches the Inbox. Intake rejects such a package with an `unofferable_tool` finding.
- Tool parameters take `description:`, not `desc:` (`RubyLLM::Tool.parameter`).
