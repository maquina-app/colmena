# Colmena

*Your team's agents, at home. · Los agentes de tu equipo, en casa.*

**[Website](https://maquina.app/colmena/)** · **[Documentation](https://maquina.app/documentation/colmena/)**

Colmena is a self-hosted web app for a small team. You upload agents packaged as `.nexo` files, bind your own model providers, secrets and MCP servers to them, and run them by hand, on a schedule or from a webhook. When an agent wants to do something that needs a person (write, run a command, pay), the run waits in the Inbox until someone approves or declines it. Your hive, your keys, your server.

What it does today:

- **Sign-in and team.** The first visitor claims the instance with a one-time setup token and becomes the owner. Everyone signs in with a password and an authenticator app (TOTP), with recovery codes. The owner invites people as maintainer, operator or viewer.
- **Connections.** Model providers (OpenAI, Anthropic, Gemini, Ollama, any OpenAI-compatible server), MCP servers (http, sse, or a local stdio command the owner allows; bearer token or OAuth) and package secrets. Values are encrypted and never shown again.
- **Packages.** Every upload goes through intake: unpack and lint in a sandbox, install its gems, read what the code does and compare it with what `nexo.yml` declares, compare with the active version, and optionally an LLM review. Blocking findings reject the version; warnings and new capabilities need a second person's approval before it can be activated.
- **Runs.** Each agent version runs in its own sandboxed worker process. Runs show their steps, the conversation (personal data as placeholders), input, result, tokens and cost, live.
- **Inbox.** Held calls and agent questions wait here. Approve, decline with a reason, answer, or always approve one MCP tool for one agent. Email, Slack and Teams notifications.
- **Triggers.** Cron schedules in any time zone, and webhooks signed the Colmena way, the GitHub, Stripe or Linear way, or with a bearer token. Webhook input is untrusted by default.
- **Operations.** Nightly backups, key rotation, run retention, an audit log, and a Doctor page and command that check the instance.

## Guides

The full documentation lives at [maquina.app/documentation/colmena](https://maquina.app/documentation/colmena/): [getting started](https://maquina.app/documentation/colmena/getting-started/), [deploy](https://maquina.app/documentation/colmena/deploy/), [security](https://maquina.app/documentation/colmena/security/) and [writing a package](https://maquina.app/documentation/colmena/writing-packages/). The same guides are in this repository:

- [User guide](docs/user-guide.md): setup, team, connections, packages, runs, the Inbox, triggers and costs.
- [Package author guide](docs/package-author-guide.md): writing, testing and packing an agent with `nexo-pack`, and what each intake finding means.
- [Deploy guide](docs/deploy-guide.md): ONCE, Kamal, HTTPS, host kernel, first deploy, backups, key rotation and upgrades.
- [Webhooks](docs/webhooks.md): for whoever sends requests to a webhook trigger.
- [Example packages](examples/README.md): `hello` and `notes-desk`.

## Tech stack

Colmena runs without Rails by decision.

- **Ruby** 4.0.10 (`.ruby-version`); the Gemfile accepts `>= 4.0, < 4.2`
- **Server:** Falcon, one process (`count 1`) with one Async reactor
- **Router:** Roda 3, with `hash_branches` for one file per area in `app/routes/`
- **Templates:** Herb through Tilt (`.html.erb`), HTML escaping on, Herb's `SecurityValidator` fatal at boot
- **Database:** SQLite in WAL mode through standalone ActiveRecord 8.1, with ActiveRecord encryption for secrets
- **Auth:** bcrypt passwords, database sessions, TOTP and recovery codes; API tokens (`col_pat_…`) for `nexo-pack push`
- **JavaScript:** Turbo 8 and Stimulus, vendored ES modules pinned in `config/importmap.rb` and served with fingerprinted, immutable URLs. No Node, no bundler. Live updates are Turbo Streams over server-sent events
- **CSS:** Tailwind CSS 4 via the standalone CLI (`tailwindcss-ruby`). Components are ERB partials in `app/views/components/`
- **Background work:** in the same process. The runs table is the queue; a dispatcher, a cron scheduler, worker supervisors, the intake runner and the backup scheduler run as tasks on the reactor.
- **Agents:** package code, `nexo_ai` and `ruby_llm` run only in worker processes, each in an [mxc](https://crmne.github.io/mxc/) OS sandbox (see Isolation)
- **Tests:** Minitest and Rack::Test, offline, against an in-memory SQLite database
- **Lint:** StandardRB for Ruby, `herb lint` for templates, Archspec for architecture rules
- **Deploy:** ONCE, from `ghcr.io/maquina-app/colmena`, or Kamal 2

## Development

Every Ruby command goes through [mise](https://mise.jdx.dev): install Ruby 4.0.10 with it (it reads `.ruby-version`) and prefix commands with `mise exec --`. A bare command falls back to the system Ruby and fails with `bundler <version> not found`.

    git clone git@github.com:maquina-app/colmena.git
    cd colmena
    mise exec -- bin/setup
    mise exec -- bin/dev

Then open http://localhost:4015 (`PORT=` changes the port).

`bin/setup` installs gems, writes a gitignored `.env` with random `COLMENA_KEY` and `COLMENA_SESSION_SECRET` (only when `.env` is missing; the app refuses to boot without them), prepares the database and builds the stylesheet. `bin/dev` rebuilds CSS on change and serves the app with Falcon. If you use foreman or overmind, `Procfile.dev` has the same two processes.

On first boot the server log prints a setup token:

    Colmena setup: open /setup and paste this token: cst_…

Every page redirects to `/setup` until the owner account exists. The [user guide](docs/user-guide.md) walks through the rest. To try an agent, pack one of the [example packages](examples/README.md) and upload it.

The app answers only the host names in `COLMENA_HOSTS`. In development the default is `localhost`, `127.0.0.1` and `[::1]`, so opening it by a LAN IP or through a tunnel gives a blank 403 (logged as `event=host.refused`) until you add that name.

Common tasks:

    mise exec -- bin/ci                              # everything CI runs: lint, Archspec, gem audit, all test suites
    CI=1 mise exec -- bin/ci                         # the same, without posting the gh-signoff status
    mise exec -- bin/rake test                       # the app's suite
    mise exec -- bin/rake test TEST=test/models/run_test.rb
    mise exec -- bin/standardrb                      # Ruby lint (--fix to autofix)
    mise exec -- bundle exec herb lint app/views     # template lint
    mise exec -- bin/archspec check                  # architecture rules in Archspec.rb
    mise exec -- bin/rake 'db:new_migration[create_things]'
    mise exec -- bin/rake db:migrate                 # migrate and dump db/schema.rb
    mise exec -- bin/console                         # IRB with the app loaded

The checks `bin/ci` runs, locally and on GitHub Actions, are listed in `config/ci.rb`. Run locally and green, it ends by signing off the commit with [gh-signoff](https://github.com/basecamp/gh-signoff); install it with `gh extension install basecamp/gh-signoff`.

The three gems under `gems/` have their own bundles: `nexo_pack` (the package CLI and the lint intake runs), `colmena-runtime` (the worker and `Colmena::Tool`) and `colmena-review` (the LLM review's worker). `bin/gem-exec <dir> <command…>` runs a command in one of them, and `bin/gem-test <4.0|4.1> <dir>` runs its suite.

## Project layout

    config.ru                 boots the app (config/environment.rb) and starts the runtime tasks
    falcon.rb                 production service definition: falcon host falcon.rb
    app/app.rb                class App < Roda: plugins and the route tree root
    app/routes/               one file per area, registered with hash_branch
    app/models/               ActiveRecord models and concerns
    app/intake/               package intake: the sandboxed cell, installer, reflection, review
    app/workers/              starting a package's worker in its sandbox, and its egress broker
    app/runtime/              tasks on the reactor: dispatcher, cron, supervisors, intake, backups
    app/views/                .html.erb rendered by Herb; components/ holds the shared partials
    app/helpers/              helpers mixed into the render scope
    app/policies/             the one policy table (roles and what they may do)
    lib/colmena/              boot checks, .env loading, Herb, health, doctor, backups, OAuth, mail
    lib/tasks/                db:*, assets:* and importmap:* rake tasks
    config/locales/{es,en}/   translations; Spanish is the default
    gems/                     nexo_pack, colmena-runtime, colmena-review
    examples/                 example packages
    docs/                     the guides
    assets/                   Tailwind source, images, app JavaScript
    vendor/javascript/        Turbo, Stimulus and pinned packages (third-party code)
    public/                   static files; public/assets/ is built and gitignored

### Herb under Roda

Tilt 2.10 maps `.html.erb` to `Tilt::HerbTemplate`, which ships with escaping off. `lib/colmena/herb_template.rb` registers `Colmena::HerbTemplate` for `.html.erb` instead. It turns escaping on and gives each template a fresh `Herb::Engine::Validators::SecurityValidator.new(fatal: true)`. Every view is compiled at boot, so a template with ERB output in an unsafe position (an attribute name, or a bare `<%= %>` inside a tag) stops the server. Use `<%= %>` for escaped output and `<%== %>` only for trusted HTML, such as `yield` in the layout.

### JavaScript

Every module is declared in `config/importmap.rb` with the importmap-rails DSL (`lib/colmena/importmap.rb` is a native port; no Rails):

    pin "application"                                  # assets/javascripts/application.js
    pin "@hotwired/turbo", to: "turbo.min.js"          # vendor/javascript/turbo.min.js
    pin_all_from "assets/javascripts/controllers", under: "controllers"

A `to:` path is looked up in `assets/javascripts/` (app code), then `vendor/javascript/` (third-party code); the same path in both, or a missing file, stops the server at boot. The layout renders the map with `<%== javascript_importmap_tags %>`. Each file is served at `/assets/js/<path>-<8-hex SHA-256>.js` with `cache-control: public, max-age=31536000, immutable`, and `data-turbo-track="reload"` makes Turbo reload the page when a deploy changes a digest. In development the map is rebuilt on every request, so new files and pins show up without a restart. `mise exec -- bin/rake importmap:json` prints the map.

Add a third-party package without Node (jspm.io resolves it; the file is committed, so the app never fetches JS at runtime):

    mise exec -- bin/rake "importmap:pin[canvas-confetti]"        # or name@version
    mise exec -- bin/rake "importmap:unpin[canvas-confetti]"

Stimulus controllers register themselves: `assets/javascripts/controllers/foo_bar_controller.js` becomes `foo-bar`, and `controllers/admin/user_controller.js` becomes `admin--user`. Import Stimulus from `"stimulus"`; `"@hotwired/stimulus"` points to the same file for packages that need it.

### Locale

A signed-in person sees their own language (set at setup or when they accept an invitation). Pages before sign-in use the `Accept-Language` header if it names Spanish or English, else the instance's default language (Team, Instance), else Spanish. Tests fail on any missing translation, and Spanish and English must define the same keys.

## Configuration

| Variable | Required | Purpose |
|---|---|---|
| `COLMENA_KEY` | yes | 64 hex characters. Encrypts secrets, keys and run content (AES-256-GCM) and keys the digests of sessions, API tokens, invitations and recovery codes. Keep a copy in a password manager: a backup without it can't be decrypted |
| `COLMENA_SESSION_SECRET` | yes | At least 64 bytes. Signs and encrypts the session cookie |
| `COLMENA_HOSTS` | in production | Comma-separated host names the app answers on. Boot refuses to start without it in production; elsewhere it defaults to `localhost`, `127.0.0.1` and `[::1]` |
| `COLMENA_TRUSTED_PROXIES` | behind a proxy | Comma-separated CIDRs of the proxies allowed to name the client in `X-Forwarded-For`, default loopback (`127.0.0.0/8`, `::1`). Every per-IP limit and the sessions list use that client address (see the [deploy guide](docs/deploy-guide.md#client-addresses)) |
| `COLMENA_PREVIOUS_KEY` | no | The old `COLMENA_KEY`, only while rotating keys (see the [deploy guide](docs/deploy-guide.md#rotating-colmena_key)) |
| `COLMENA_DB` | no | SQLite path, default `storage/colmena.sqlite3` |
| `COLMENA_PACKAGES` | no | Where uploaded packages are stored, default `storage/packages` |
| `COLMENA_RUNTIMES` | no | Where installed package runtimes live, default `storage/runtimes` |
| `COLMENA_BACKUPS` | no | Where nightly backups go, default `backups/` |
| `COLMENA_WORKER_USER` | no | The Unix user workers run as, default `colmena-worker` (set in the Docker image) |
| `COLMENA_SMTP_URL` | no | `smtp://user:pass@host:port` for Inbox email notifications; without it no email is sent |
| `COLMENA_MAIL_FROM` | no | Sender of those emails |
| `COLMENA_LITESTREAM_URL` | no | Set when the optional Litestream accessory streams the database; Doctor reports it |
| `COLMENA_SETUP_TOKEN` | no | The token that claims a new instance. Leave it unset: the server generates one and prints it on first boot |
| `COLMENA_LOCALE` | no | `es` makes `bin/colmena doctor` print Spanish (it also follows `LC_ALL`, `LC_MESSAGES` and `LANG`) |
| `PORT` | no | Port for `falcon host`, default 80 (`bin/dev` uses 4015) |

In development these come from `.env`. In production they come from the environment, never from a file in the repository. Generate the two secrets with:

    ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'   # COLMENA_KEY
    ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'   # COLMENA_SESSION_SECRET

## Backstage / ops

There are no ops dashboards. Colmena doesn't use Solid Queue, Mission Control or Solid Errors, so there is nothing to mount and no backstage credentials. `/up` answers `200 OK` when the process is up, SQLite responds and every migration has run; otherwise `503` with `Migrations pending` or `Database unavailable`. kamal-proxy uses it as the health check.

Doctor checks the deeper things: Ruby and SQLite settings, the two secrets, the views, whether intake, workers and shell commands run confined, each active agent's isolation, the last backup and whether a copy of `COLMENA_KEY` was confirmed. Owners and maintainers see it at `/doctor`; on the server, `bin/colmena doctor` prints the same checks with the sandbox's reasons and exits 1 when one fails.

## Deploy

The quickest way is [ONCE](https://github.com/basecamp/once): `once deploy ghcr.io/maquina-app/colmena --host colmena.example.com`. GitHub Actions publishes that image (`amd64` and `arm64`) from `main` once CI passes, and `lib/colmena/once.rb` turns ONCE's settings into Colmena's (see the [deploy guide](docs/deploy-guide.md#deploy-with-once)).

Or Kamal 2, configured in `config/deploy.yml`, with secrets read from the environment through `.kamal/secrets`. The image is built from `Dockerfile` (one Ruby, 4.0.10: the installer refuses packages that need another) and starts with `falcon host falcon.rb` on port 80. Before Falcon, every boot runs `bin/colmena prepare`, which creates the database on a new volume and runs any pending migrations. The [deploy guide](docs/deploy-guide.md) has the steps, from secrets and HTTPS to backups, key rotation and upgrades.

### Isolation

Everything that runs package code runs in an [mxc](https://crmne.github.io/mxc/) OS sandbox inside the one Colmena container: the intake cell (`nexo-pack intake`, `app/intake/sandbox.rb`), each package's worker (`app/workers/sandbox.rb`, as the `colmena-worker` user) and, nested in the worker, each shell command a model runs. Intake reads only the Ruby toolchain, nexo_pack's bundle and the one uploaded file, and writes only its own temp dir. A worker reads its own runtime and writes its own workspace; it has no network of its own, and reaches only its model provider, its MCP servers and the hosts its `nexo.yml` lists, through a broker in the server. A shell command gets the run's workspace and no network. No package runs in a container of its own: there is no Docker socket in the container, and intake refuses a package that declares `isolation: container`.

In Docker's default container mxc runs on **Landlock**, under Docker's default seccomp profile, with no extra `security-opt`, capabilities or devices. That needs a host kernel with Landlock enabled and its TCP rules (Linux 6.7 or newer, with `landlock` listed when you run `cat /sys/kernel/security/lsm` on the host; the container can't read that file): on an older kernel Landlock runs but can't stop a connection, so the sandbox's live network probe marks it unavailable. Landlock can't stop UDP on any kernel, so on Landlock sandboxed code can still send datagrams (DNS included). That is accepted on purpose: packages are the team's own agents, uploaded by signed-in owners and maintainers, not third-party code; the sandbox guards against a mistake or a compromised dependency reaching the app's files, secrets or TCP services. Closing UDP too would need Bubblewrap, which means relaxing seccomp for the whole web container, a larger risk than the one it removes. Check it in the container after deploying:

    bin/kamal app exec "setpriv --reuid=1000 --regid=1000 --init-groups --inh-caps=+setuid,+setgid,+kill --ambient-caps=+setuid,+setgid,+kill --securebits=+noroot,+noroot_locked -- bin/colmena doctor"

`kamal app exec` runs as root, so `setpriv` starts doctor the way the image's `CMD` starts the server: as uid 1000, with exactly `CAP_SETUID`, `CAP_SETGID` and `CAP_KILL`, the capabilities it needs to start and stop workers as `colmena-worker`. Run as root, doctor checks root's view instead; run as uid 1000 without those capabilities (`setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena doctor`), it can't switch to the worker user, so the workers row is a to do that prints this command instead of a verdict. Doctor prints English; for Spanish, start the command with `env COLMENA_LOCALE=es` (it also follows `LC_ALL`, `LC_MESSAGES` and `LANG`).

A host that can't run the sandbox never runs package code unconfined: boot prints the reason on stderr, `bin/colmena doctor` fails its checks, every upload is rejected with "The check couldn't run safely", and a shell command answers the model "sandbox unavailable". Once the host is fixed, uploading the same file again re-runs its intake.

On macOS (development), mxc uses Seatbelt. Seatbelt sandboxes don't nest, so inside a worker a model's shell commands are refused there; Linux confines them.

### Backups

Every night at 03:00 in the owner's time zone, Colmena writes one archive, `colmena-<UTC yyyymmddThhmmssZ>.tar.gz`, to `COLMENA_BACKUPS` and keeps the last 7. Each archive holds a consistent online copy of the database (`colmena.sqlite3`), the uploaded packages (`storage/packages/`) and `BACKUP.txt` (version, schema version, time, sizes). Installed runtimes, sockets and tmp are left out: they are rebuilt. `.env`, `COLMENA_KEY` and `COLMENA_SESSION_SECRET` are never in an archive, so a stolen backup stays unreadable, and a backup is useless without the key: keep a copy of `COLMENA_KEY` in a password manager. Doctor shows the last copy and fails when it is older than 26 hours (look for `backup.failed` in the logs). Taking one by hand, restoring, and the optional Litestream stream are in the [deploy guide](docs/deploy-guide.md#backups).

## License

Colmena is released under the [MIT License](LICENSE.txt).
