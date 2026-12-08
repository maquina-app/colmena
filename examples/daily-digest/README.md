# daily-digest

A scheduled Nexo agent packaged for Colmena that reads a public GitHub repository and remembers
between runs. Each run gets `{"repo": "owner/name"}`, reads when the last finished run for that
repository ended from `Colmena.memory` (the first run covers the last 24 hours), and asks the
model for a one-paragraph digest. The model calls `repo_activity`, a read tool that lists the
commits and the issues and pull requests created or updated since then through
`ctx.http("api.github.com")`. The run returns `{repo, since, until, digest}` and saves `until`.

It declares `capabilities.memory: true`, one read tool and one host (`api.github.com`). It
writes nothing outside its own memory. No token is needed: GitHub allows 60 unauthenticated
requests an hour per IP, and each run makes two, so a schedule of once a day or once an hour
for a few repositories stays well under it. `repo_activity` lists at most 30 commits and 30
issues and pull requests; the digest says so when a busy repository hits that cap.

Pair it with a schedule trigger whose input is `{"repo": "rails/rails"}`. Each repository keeps
its own `since` (memory key `since.<owner>.<name>`), so one agent can serve several triggers.

```sh
bundle install       # writes Gemfile.lock (Colmena installs only from it) and the test gems
nexo-pack lint       # the same checks Colmena runs at upload
nexo-pack test       # Minitest, offline: model calls stubbed, ctx.http faked, Colmena.memory a Hash
nexo-pack pack       # writes daily-digest-VERSION.nexo
```
