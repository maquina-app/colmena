# daily-digest

A scheduled Nexo agent packaged for Colmena that reads a public GitHub repository and remembers
between runs. Each run gets `{"repo": "owner/name"}`, reads when the last finished run for that
repository ended from `Colmena.memory` (the first run covers the last 24 hours), and asks the
model for a one-paragraph digest. The model calls `repo_activity`, a read tool that lists the
commits and the issues and pull requests created or updated since then through
`ctx.http("api.github.com")`. The run returns `{repo, since, until, digest}`, saves `until`,
and saves the digest as two files, `digest.md` and `digest.json`, which people download from
the run's Outputs tab and a trigger's **Send outputs to** delivers.

The team can give it a standing focus per repository: add `"focus": "anything touching Active
Record encryption"` to one run's input. The model saves it with Colmena's `remember` tool,
which waits for a person in the Inbox (the key and the exact text are shown there), and every
later run reads it back with `recall` and starts the digest with what touched it. The focus is
the one thing the model decides to keep; `until` stays in code, because the workflow knows
exactly what to keep there.

It declares `capabilities.memory: true` and `outputs: true`, two read tools (`repo_activity`,
`recall`), one write tool (`remember`) and one host (`api.github.com`). It writes nothing
outside its own memory and the run's files. No token is needed: GitHub allows 60 unauthenticated
requests an hour per IP, and each run makes two, so a schedule of once a day or once an hour
for a few repositories stays well under it. `repo_activity` lists at most 30 commits and 30
issues and pull requests; the digest says so when a busy repository hits that cap.

Pair it with a schedule trigger whose input is `{"repo": "rails/rails"}`. Each repository keeps
its own `since` and focus (memory keys `since.<owner>.<name>` and `focus.<owner>.<name>`), so one agent can serve several triggers.

```sh
bundle install       # writes Gemfile.lock (Colmena installs only from it) and the test gems
nexo-pack lint       # the same checks Colmena runs at upload
nexo-pack test       # Minitest, offline: model calls stubbed, ctx.http faked, Colmena.memory a Hash, recall/remember and Colmena.output stand-ins
nexo-pack pack       # writes daily-digest-VERSION.nexo
```
