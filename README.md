# Colmena

*Your team's agents, at home. · Los agentes de tu equipo, en casa.*

Colmena is a self-hosted web app where a small team uploads `.nexo` agent packages, binds its own model providers, secrets and MCP servers, and runs agents by hand, on a schedule or from a webhook, with people approving held calls. Your hive, your keys, your server.

This repository is the boot skeleton: the web process starts, talks to its database and renders a branded page in Spanish or English. Agents, runs, triggers, auth and workers come in the next changes, following the Technical Guide.

## Tech stack

Colmena runs without Rails by decision (see the Technical Guide).

- **Ruby** 4.0.10 (`.ruby-version`); the Gemfile accepts `>= 4.0, < 4.2`
- **Server:** Falcon, one process (`count 1`) with one Async reactor
- **Router:** Roda 3, with `hash_branches` for one file per area in `app/routes/`
- **Templates:** Herb through Tilt (`.html.erb`), HTML escaping on, Herb's `SecurityValidator` fatal at boot
- **Database:** SQLite in WAL mode through standalone ActiveRecord 8.1
- **Auth:** not in this skeleton yet. The plan is a small module: bcrypt passwords, database sessions, TOTP
- **JavaScript:** Turbo 8 and Stimulus, vendored ES modules pinned in `config/importmap.rb` and served with fingerprinted, immutable URLs. No Node, no bundler
- **CSS:** Tailwind CSS 4 via the standalone CLI (`tailwindcss-ruby`), with the brand tokens from the Brand Guide. Components will be ERB partials with a shadcn-style API, ported from maquina_components
- **Background work:** none yet. The runs table will be the queue (dispatcher and cron scheduler in-process); no Solid Queue, no Redis
- **Tests:** Minitest and Rack::Test, offline, against an in-memory SQLite database
- **Lint:** StandardRB for Ruby, `herb lint` for templates
- **Deploy:** Kamal 2

## Getting started

    git clone git@github.com:maquina-app/colmena.git
    cd colmena
    bin/setup
    bin/dev

Then open http://localhost:4015.

`bin/setup` installs gems, writes a gitignored `.env` with development values for `COLMENA_KEY` and `COLMENA_SESSION_SECRET` (the app refuses to boot without them), migrates and seeds the database, and builds the stylesheet. `bin/dev` rebuilds CSS on change and serves the app with Falcon. If you use foreman or overmind, `Procfile.dev` has the same two processes.

There's no sign-in yet. The home page and `/up` are the only routes.

Common tasks:

    bin/ci                                          # everything CI runs: lint, gem audit, tests (needs network + Node)
    bundle exec rake test                           # the suite
    bundle exec standardrb                          # Ruby lint
    bundle exec herb lint app/views                 # template lint (runs @herb-tools/linter through npx)
    bin/rake 'db:new_migration[create_users]'       # new migration in db/migrate
    bin/rake db:migrate                             # migrate and dump db/schema.rb
    bin/console                                     # IRB with the app loaded

The checks `bin/ci` runs, locally and on GitHub Actions, are listed in `config/ci.rb`. Run locally and green, it ends by signing off the commit with [gh-signoff](https://github.com/basecamp/gh-signoff); install it with `gh extension install basecamp/gh-signoff`.

## Project layout

The layout follows the Technical Guide, not a Rails app.

    config.ru                 boots the app (config/environment.rb) behind Rack::Attack
    falcon.rb                 production service definition: falcon host falcon.rb
    app/app.rb                class App < Roda: plugins and the route tree root
    app/routes/               one file per UI area, registered with hash_branch
    app/models/               ActiveRecord models and concerns
    app/runtime/              long-lived tasks in the Colmena process (dispatcher, cron, supervisors)
    app/views/                .html.erb rendered by Herb; components/ holds the shared partials
    app/helpers/              helpers mixed into the render scope
    app/policies/             the one policy table
    lib/colmena/              boot checks, .env loading, the Herb template class, health check, import maps
    lib/tasks/                db:*, assets:* and importmap:* rake tasks
    config/boot.rb            load path, .env, database and i18n (enough for rake)
    config/environment.rb     full boot: checks, database connection, view compilation, import map
    config/importmap.rb       JavaScript pins
    config/database.rb        ActiveRecord connection, SQLite pragmas, schema helpers
    config/locales/{es,en}/   translations; Spanish is the default
    assets/stylesheets/       Tailwind source with the brand tokens
    assets/javascripts/       application.js and controllers/ (app code)
    vendor/javascript/        Turbo, Stimulus, stimulus-loading and pinned packages (third-party code)
    public/                   static files; public/assets/ is built and gitignored

### Herb under Roda

Tilt 2.10 maps `.html.erb` to `Tilt::HerbTemplate`, which ships with escaping off. `lib/colmena/herb_template.rb` registers `Colmena::HerbTemplate` for `.html.erb` instead. It turns escaping on and gives each template a fresh `Herb::Engine::Validators::SecurityValidator.new(fatal: true)`. Every view is compiled at boot, so a template with ERB output in an unsafe position (an attribute name, or a bare `<%= %>` inside a tag) stops the server. Use `<%= %>` for escaped output and `<%== %>` only for trusted HTML, such as `yield` in the layout. This covers verification item 4 of the Technical Guide.

### JavaScript

Every module is declared in `config/importmap.rb` with the importmap-rails DSL (`lib/colmena/importmap.rb` is a native port; no Rails):

    pin "application"                                  # assets/javascripts/application.js
    pin "@hotwired/turbo", to: "turbo.min.js"          # vendor/javascript/turbo.min.js
    pin_all_from "assets/javascripts/controllers", under: "controllers"

A `to:` path is looked up in `assets/javascripts/` (app code), then `vendor/javascript/` (third-party code); the same path in both, or a missing file, stops the server at boot. The layout renders the map with `<%== javascript_importmap_tags %>`. Each file is served at `/assets/js/<path>-<8-hex SHA-256>.js` with `cache-control: public, max-age=31536000, immutable`, and `data-turbo-track="reload"` makes Turbo reload the page when a deploy changes a digest. In development the map is rebuilt on every request, so new files and pins show up without a restart. `bin/rake importmap:json` prints the map.

Add a third-party package without Node (jspm.io resolves it; the file is committed, so the app never fetches JS at runtime):

    bin/rake "importmap:pin[canvas-confetti]"        # or name@version
    bin/rake "importmap:unpin[canvas-confetti]"

Stimulus controllers register themselves: `assets/javascripts/controllers/foo_bar_controller.js` becomes `foo-bar`, and `controllers/admin/user_controller.js` becomes `admin--user`. Import Stimulus from `"stimulus"`; `"@hotwired/stimulus"` points to the same file for packages that need it.

### Locale

Each request uses the `Accept-Language` header if it names Spanish or English, and Spanish otherwise. Once users exist, their own `locale` goes first. Tests fail on any missing translation, and Spanish and English must define the same keys.

## Configuration

| Variable | Required | Purpose |
|---|---|---|
| `COLMENA_KEY` | yes | 64 hex characters. Will encrypt secrets (AES-256-GCM). Keep a copy in a password manager: a backup without it can't be decrypted |
| `COLMENA_SESSION_SECRET` | yes | At least 64 bytes. Signs and encrypts the session cookie |
| `COLMENA_DB` | no | SQLite path, default `storage/colmena.sqlite3` |
| `COLMENA_BACKUPS` | no | Where nightly backups go, default `backups/` (see Deploy, Backups) |
| `COLMENA_SMTP_URL` | no | `smtp://user:pass@host:port` for Inbox email notifications; without it no email is sent |
| `COLMENA_MAIL_FROM` | no | Sender of those emails |
| `COLMENA_LITESTREAM_URL` | no | Set when the optional Litestream accessory streams the database; Doctor reports it |
| `PORT` | no | Port for `falcon host`, default 80 |

In development these come from `.env`. In production they come from the environment, never from a file in the repository. Generate them with:

    ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'   # COLMENA_KEY
    ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'   # COLMENA_SESSION_SECRET

## Backstage / ops

There are no ops dashboards. Colmena doesn't use Solid Queue, Mission Control or Solid Errors, so there is nothing to mount and no backstage credentials. `/up` answers `200 OK` when the process is up, SQLite responds and every migration has run; otherwise `503` with `Migrations pending` or `Database unavailable`. kamal-proxy uses it as the health check. `bin/colmena doctor` runs the deeper checks.

## Deploy

Kamal 2, configured in `config/deploy.yml`, with secrets read from the environment through `.kamal/secrets`. The image is built from `Dockerfile` (one Ruby, 4.0.10: the Installer refuses packages that need another) and starts with `falcon host falcon.rb` on port 80. Before Falcon, every boot runs `bin/colmena prepare`, which creates the database on a new volume and runs any pending migrations (a no-op when there are none), so neither the first deploy nor one that adds migrations needs a separate step. SQLite and the uploaded packages live on the `colmena_storage` volume at `/colmena/storage`; backups go to the `colmena_backups` volume at `/colmena/backups`.

Before the first deploy, replace the placeholders in `config/deploy.yml` (image, host, proxy host, registry user) and export `KAMAL_REGISTRY_PASSWORD`, `COLMENA_KEY` and `COLMENA_SESSION_SECRET`. `COLMENA_SMTP_URL` is optional: to send Inbox emails, uncomment it in `.kamal/secrets` and under `env.secret` in `config/deploy.yml`, and export it. Then:

    bin/kamal setup     # first deploy
    bin/kamal deploy    # later deploys
    bin/kamal logs

### Isolation

Everything that runs package code runs in an [mxc](https://crmne.github.io/mxc/) OS sandbox inside the one Colmena container: the intake cell (`nexo-pack intake`, `app/intake/sandbox.rb`), each package's worker (`app/workers/sandbox.rb`, as the `colmena-worker` user) and, nested in the worker, each shell command a model runs. Intake reads only the Ruby toolchain, nexo_pack's bundle and the one uploaded file, and writes only its own temp dir. A worker reads its own runtime and writes its own workspace. A shell command gets the run's workspace and no network. No package runs in a container of its own: there is no Docker socket in the container, and intake refuses a package that declares `isolation: container`.

In Docker's default container mxc runs on **Landlock**, under Docker's default seccomp profile, with no extra `security-opt`, capabilities or devices. That needs a host kernel with Landlock enabled and its TCP rules (Linux 6.7 or newer, with `landlock` listed when you run `cat /sys/kernel/security/lsm` on the host; the container can't read that file): on an older kernel Landlock runs but can't stop a connection, so the sandbox's live network probe marks it unavailable. Landlock can't stop UDP on any kernel, so on Landlock sandboxed code can still send datagrams (DNS included). That is accepted on purpose: packages are the team's own agents, uploaded by signed-in owners and maintainers, not third-party code; the sandbox guards against a mistake or a compromised dependency reaching the app's files, secrets or TCP services. Closing UDP too would need Bubblewrap, which means relaxing seccomp for the whole web container, a larger risk than the one it removes. Check it in the container after deploying:

    bin/kamal app exec "setpriv --reuid=1000 --regid=1000 --init-groups --inh-caps=+setuid,+setgid,+kill --ambient-caps=+setuid,+setgid,+kill --securebits=+noroot,+noroot_locked -- bin/colmena doctor"

`kamal app exec` runs as root, so `setpriv` starts doctor the way the image's `CMD` starts the server: as uid 1000, with exactly `CAP_SETUID`, `CAP_SETGID` and `CAP_KILL`, the capabilities it needs to start and stop workers as `colmena-worker`. Run as root, doctor checks root's view instead; run as uid 1000 without those capabilities (`setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena doctor`), it can't switch to the worker user, so the workers row is a to do that prints this command instead of a verdict. Doctor prints English; for Spanish, start the command with `env COLMENA_LOCALE=es` (it also follows `LC_ALL`, `LC_MESSAGES` and `LANG`).

A host that can't run the sandbox never runs package code unconfined: boot prints the reason on stderr, `bin/colmena doctor` fails its checks, every upload is rejected with "The check couldn't run safely", and a shell command answers the model "sandbox unavailable". Once the host is fixed, uploading the same file again re-runs its intake.

### Backups

Every night at 03:00 in the owner's time zone, Colmena writes one archive, `colmena-<UTC yyyymmddThhmmssZ>.tar.gz`, to `COLMENA_BACKUPS` (default `backups/` next to `storage/`) and keeps the last 7. Each archive holds a consistent online copy of the database (`colmena.sqlite3`), the uploaded packages (`storage/packages/`) and `BACKUP.txt` (version, schema version, time, sizes). Installed runtimes, sockets and tmp are left out: they are rebuilt. `.env`, `COLMENA_KEY` and `COLMENA_SESSION_SECRET` are never in an archive, so a stolen backup stays unreadable, and a backup is useless without the key: keep a copy of `COLMENA_KEY` in a password manager. Doctor shows the last copy and fails when it is older than 26 hours (look for `backup.failed` in the logs). To take one now:

    bin/kamal app exec --reuse "setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena backup"

`kamal app exec` runs as root, so `setpriv` makes the archive the server's like the nightly ones. It prints only the archive's name and size, or only the error class. Copy archives off the server with `docker cp` or from the volume.

To restore:

1. Stop the app: `bin/kamal app stop`.
2. On the host, extract the archive into the `colmena_storage` volume: its `colmena.sqlite3` becomes `storage/colmena.sqlite3` (delete any `colmena.sqlite3-wal` and `-shm` left there), and `storage/packages/` replaces the packages directory. Keep the files owned by uid 1000.
3. Make sure `COLMENA_KEY` is the same key the backup was taken with: it is never in the archive.
4. Start the app: `bin/kamal app boot`. The supervisors reinstall each active version's runtime, and runs that were in flight are finished as interrupted.

**Litestream (optional).** To also stream the database continuously to S3-compatible storage, uncomment the `litestream` accessory in `config/deploy.yml` and put the bucket in its `cmd`, uncomment `LITESTREAM_ACCESS_KEY_ID` and `LITESTREAM_SECRET_ACCESS_KEY` in `.kamal/secrets` and export them, set `COLMENA_LITESTREAM_URL` in the app's env, and run `bin/kamal accessory boot litestream` and `bin/kamal deploy`. Doctor then adds "also streamed with Litestream" (it reads the setting; it does not check the replica). The nightly archives keep running either way, and they carry the packages, which Litestream does not. The stream carries the database as it is on disk: columns declared with `encrypts` stay encrypted, every other column (names, run payloads and results) reaches the bucket in plaintext, so use a private bucket with server-side encryption. Pin the accessory image to a digest before you rely on it.

### First production deploy

- Set `COLMENA_HOSTS` (in `config/deploy.yml`) to the host names the app answers on. Boot refuses to start without it in production.
- Confirm kamal-proxy forwards the `Host` header: otherwise every page answers 403 while `/up` stays green, and the logs show `event=host.refused`.
- Serve it over HTTPS (kamal-proxy with `ssl: true`, or a proxy that ends TLS and sends `X-Forwarded-Proto: https`). Production sends HSTS and `upgrade-insecure-requests`, so over plain HTTP no form can finish: the setup and sign-in pages say so, and `/setup` and invitation links refuse to be used until the request arrives over HTTPS.
- Over HTTPS, confirm the response carries `Strict-Transport-Security` and the `__Host-colmena` cookie arrives with `Secure`.
- Run `bin/kamal app exec "setpriv --reuid=1000 --regid=1000 --init-groups --inh-caps=+setuid,+setgid,+kill --ambient-caps=+setuid,+setgid,+kill --securebits=+noroot,+noroot_locked -- bin/colmena doctor"` (see Isolation) and fix every FAIL.
- Save a copy of `COLMENA_KEY` outside the server and confirm it in Team, Instance.
