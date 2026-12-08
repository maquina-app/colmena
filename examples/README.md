# Example packages

Small `.nexo` packages to try Colmena with. Each one lints clean and passes intake.

| Package | What it shows |
| --- | --- |
| `hello` | The smallest package: one workflow, one agent, no tools. Run it from the agent page with `{"text": "…"}`. |
| `notes-desk` | A read tool that runs on its own (`list_notes`) and a write tool that waits for a person in the Inbox (`save_note`). Pair it with a webhook trigger to see an untrusted run. |
| `daily-digest` | Memory between runs: a workflow that reads `last_seen_at` from `Colmena.memory`, asks the model for a one-paragraph note since then and saves the new time (`capabilities.memory: true`). Give it a schedule trigger: each run's `since` is the last finished run's `until`. |

The Gemfiles leave out `colmena-runtime` (not on rubygems; the worker loads it), and each `test/test_helper.rb` defines a stand-in `Colmena::Tool` (or, in `daily-digest`, a Hash-backed `Colmena.memory`), as `nexo-pack new` generates them. Pack one from this directory (`nexo_pack` isn't published yet, so run it from the repo; `gems/nexo_pack/README.md` shows how to install it):

    cd gems/nexo_pack
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack lint ../../examples/notes-desk
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack pack ../../examples/notes-desk --out /tmp/notes-desk.nexo

Then upload the file from Agents, Upload package, bind a model provider on the agent's Connections tab, approve it on Findings and activate it on Versions. Both packages install and run on macOS (Seatbelt) and in the Docker image (Landlock).

## Known gaps (December 2026)

- An agent with a write tool needs `permissions :approve`: Nexo's default, `:read_only`, leaves gated write tools out of the model's schema, so the model never sees `save_note` and nothing reaches the Inbox. Intake rejects such a package with an `unofferable_tool` finding.
- Tool parameters take `description:`, not `desc:` (`RubyLLM::Tool.parameter`).
