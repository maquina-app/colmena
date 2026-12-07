# Example packages

Small `.nexo` packages to try Colmena with. Each one lints clean and passes intake.

| Package | What it shows |
| --- | --- |
| `hello` | The smallest package: one workflow, one agent, no tools. Run it from the agent page with `{"text": "…"}`. |
| `notes-desk` | A read tool that runs on its own (`list_notes`) and a write tool that waits for a person in the Inbox (`save_note`). Pair it with a webhook trigger to see an untrusted run. |

Pack one from this directory (`nexo_pack` isn't published yet, so run it from the repo):

    cd gems/nexo_pack
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack lint ../../examples/notes-desk
    BUNDLE_GEMFILE=$PWD/Gemfile mise exec -- bundle exec exe/nexo-pack pack ../../examples/notes-desk --out /tmp/notes-desk.nexo

Then upload the file from Agents, Upload package.

## Known gaps (December 2026)

- The Gemfiles leave out `colmena-runtime`, which `nexo-pack new` adds: it isn't on rubygems, so `bundle lock` fails with it. The worker puts it on the load path itself.
- `nexo-pack test` fails for `notes-desk` with `uninitialized constant Colmena`: `Colmena::Tool` lives in `colmena-runtime`.
- Installing any package that depends on `nexo_ai` currently fails inside the install sandbox (`bundle install exited with 5`), on Docker and on macOS. See the evaluation notes before relying on these examples.
- Tool parameters take `description:`, not `desc:` (`RubyLLM::Tool.parameter`).
