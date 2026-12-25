# Deploy guide

Two ways to run Colmena on a server: [ONCE](#deploy-with-once), which installs the published image, or Kamal 2, which builds your own and is what the rest of this guide covers: what the host needs, secrets, HTTPS, the first deploy, one-off commands, backups, key rotation and upgrades, plus reaching a development instance through a tunnel. The commands run from a clone of the repository on your machine; `bin/kamal` is Kamal from the app's bundle (prefix it with `mise exec --` if you use mise).

## Deploy with ONCE

[ONCE](https://github.com/basecamp/once) installs, updates and backs up Docker apps on one machine. The image is `ghcr.io/maquina-app/colmena`, for `amd64` and `arm64`. The host needs the same kernel as below (Linux 6.7 or newer with Landlock) and a host name pointing at it, because Colmena works only over HTTPS: don't use a `localhost` name, and don't turn TLS off in ONCE unless [a tunnel ends HTTPS](#once-behind-a-cloudflare-tunnel) in front of it.

    curl https://get.once.com | ONCE_INTERACTIVE=false sh
    once deploy ghcr.io/maquina-app/colmena --host colmena.example.com

Find the setup token, then continue at `https://colmena.example.com/setup`:

    docker logs $(docker ps -qf name=once-app-colmena) 2>&1 | grep "Colmena setup"

Nothing else is required. Colmena takes its settings from ONCE (`lib/colmena/once.rb`):

| Colmena | From ONCE |
|---|---|
| `COLMENA_KEY`, `COLMENA_SESSION_SECRET` | derived from `SECRET_KEY_BASE` |
| `COLMENA_HOSTS` | the host in `BASE_URL` |
| `COLMENA_TRUSTED_PROXIES` | the container's own private network, where ONCE's proxy is |
| `COLMENA_SMTP_URL`, `COLMENA_MAIL_FROM` | the email settings |
| database, packages, runtimes, nightly archives | `/storage` |

To override one, set it in the app's environment in the ONCE dashboard. `once update --env` replaces every variable set there, not only the one you name.

- **Keep a copy of `SECRET_KEY_BASE`.** Without it the data can't be read. `once keys reset` changes it, and an instance that already has data can no longer read its secrets.
- **ONCE's backup files contain that key**, next to the data it encrypts, unlike Colmena's nightly archives. Store them as you would the key.
- **Backups** copy the whole `/storage` volume, Colmena's last 7 nightly archives and the installed agents included. Restored on another architecture, the server installs each agent again when it starts.
- **Updates** restart the server, so runs in progress finish as interrupted, as with Kamal. ONCE updates by itself unless you deploy with `--auto-update=false`.
- **No process limit.** ONCE can't set the container's `pids-limit`. Workers keep their own limit of 512 processes.

Doctor, as the server runs:

    docker exec $(docker ps -qf name=once-app-colmena) setpriv --reuid=1000 --regid=1000 --init-groups --inh-caps=+setuid,+setgid,+kill --ambient-caps=+setuid,+setgid,+kill --securebits=+noroot,+noroot_locked -- bin/colmena doctor

### ONCE behind a Cloudflare Tunnel

A server at home, or without ports open to the internet, can use a tunnel. Cloudflare then ends HTTPS and the tunnel reaches ONCE's proxy over plain HTTP on the same machine, so ONCE must not ask for a certificate or redirect to HTTPS. This is the one case for turning its TLS off:

    once deploy ghcr.io/maquina-app/colmena --host colmena.example.com --disable-tls

Point the tunnel at ONCE's proxy, not at the container, in `cloudflared`'s `config.yml`:

    ingress:
      - hostname: colmena.example.com
        service: http://localhost:80
      - service: http_status:404

People still use `https://colmena.example.com`: the proxy passes on the scheme Cloudflare reports. Leave TLS on for a host name that points straight at the server. Run a tunnel for one instance only: started on two machines, the same tunnel splits requests between them.

## What you need

- **A Linux host with Docker** and a kernel with Landlock and its TCP rules: **Linux 6.7 or newer**, with `landlock` listed in

      cat /sys/kernel/security/lsm

  Run that on the host, not in the container (the container can't read it). Colmena runs every piece of package code in an mxc sandbox, which in Docker's default container uses Landlock. On an older kernel, or without `landlock` in that list, the sandbox is unavailable and Colmena rejects every upload and starts no agent. It never runs package code unconfined. See README, Isolation.
- **A host name** pointing at the server, for HTTPS.
- **A container registry** Kamal can push to.
- The image is built for `amd64` (`builder.arch` in `config/deploy.yml`).

Colmena needs no `security-opt`, extra capabilities or devices: leave `options:` out of `config/deploy.yml`.

## Configure

Edit `config/deploy.yml` and replace the placeholders:

- `image`: your registry and image name.
- `servers.web.hosts`: the server's address.
- `proxy.host`: the host name people will open.
- `registry.username`.
- `env.clear.COLMENA_HOSTS`: the host names the app answers on, comma-separated. Usually the same as `proxy.host`. Boot refuses to start in production without it, and any other `Host` gets a blank 403, logged as `event=host.refused`.
- `env.clear.COLMENA_MAIL_FROM`: the sender of notification emails.
- `env.clear.COLMENA_TRUSTED_PROXIES`: the network kamal-proxy reaches the app from. See [Client addresses](#client-addresses).

The database and uploaded packages live on the `colmena_storage` volume at `/colmena/storage`; nightly backups go to `colmena_backups` at `/colmena/backups`.

## Secrets

`.kamal/secrets` reads every secret from the environment of the machine that runs `kamal`. Never write values into that file or into the image.

Generate the two instance secrets once:

    ruby -rsecurerandom -e 'puts SecureRandom.hex(32)'   # COLMENA_KEY: 64 hex characters
    ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'   # COLMENA_SESSION_SECRET: at least 64 bytes

Keep both in a password manager, and export them with your registry password before every `kamal` command:

    export KAMAL_REGISTRY_PASSWORD=…
    export COLMENA_KEY=…
    export COLMENA_SESSION_SECRET=…

`COLMENA_KEY` encrypts every secret, provider key, token and run content in the database. A backup is useless without it, and it is never in a backup. Losing it means losing the data.

**Email (optional).** Inbox notifications by email need an SMTP server. Uncomment `COLMENA_SMTP_URL` in `.kamal/secrets` and under `env.secret` in `config/deploy.yml`, and export it:

    export COLMENA_SMTP_URL=smtp://user:pass@smtp.example.com:587

Without it, Colmena sends no email; Slack and Teams notifications still work.

## HTTPS

`proxy.ssl: true` in `config/deploy.yml` has kamal-proxy terminate TLS for `proxy.host`. Keep it. A production Colmena doesn't work over plain HTTP:

- The session cookie is `__Host-colmena`, which browsers accept only when it is `Secure`, that is, over HTTPS. Over HTTP, signing in never sticks. A second one, `__Host-colmena_known`, marks a browser that has signed in before, so someone else's failed attempts can't use up its own; it holds no personal data and signs nobody in.
- Every response carries `Strict-Transport-Security` and a content security policy with `upgrade-insecure-requests`, so the browser sends form posts and their redirects to `https://`. Over plain HTTP the browser stays on the form after you submit it. The setup and sign-in pages say Colmena must be served over HTTPS, and `/setup` and invitation links create nothing until a request arrives over HTTPS (the scheme as Rack reads it, `X-Forwarded-Proto` included), so the setup token and invitation stay unused.

If TLS ends at a load balancer in front of the server instead, make sure it forwards the original `Host` header.

## Client addresses

Every per-IP limit (sign-in, codes, password resets, uploads, webhooks) and the address in Account → Sessions use the client's address. Colmena takes it from `X-Forwarded-For` only when the request comes from an address in `COLMENA_TRUSTED_PROXIES` (comma-separated CIDRs, default loopback: `127.0.0.0/8` and `::1`). The `Forwarded:` header is never read. From any other address, the address the connection came from is the client.

Under Kamal, kamal-proxy runs in its own container and reaches the app over Docker's `kamal` network, so the app sees the proxy's address on that network, not loopback. Set `COLMENA_TRUSTED_PROXIES` to that network's subnet. Docker picks the subnet when it creates the network, so look it up on the server rather than assuming it:

    docker network inspect kamal --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}'

`config/deploy.yml` ships `172.18.0.0/16`, a common value, as a placeholder. Trust only that network: any container on it can name any client. Keep other services off it, or list just the proxy's address.

A wrong or missing value fails safe but blunt. Nobody can forge an address, but every person then shares the proxy's address, so ten failed sign-ins from anyone lock everyone out for three minutes. After the first deploy, sign in and check Account → Sessions: it should show your public address, not a `172.x` one. If it doesn't, also check that kamal-proxy sets `X-Forwarded-For` in your version: Colmena reads the last address in that header that isn't a trusted proxy. Doctor shows a to do, naming the proxy's address, once a request carrying `X-Forwarded-For` arrives from a private address the setting doesn't cover; it clears when the server restarts with that network added.

If another proxy or load balancer sits in front of kamal-proxy, add its addresses too, or every client appears as that proxy. Boot refuses a value that isn't a list of addresses or CIDRs.

## First deploy

    bin/kamal setup

Kamal builds the image from a git clone of your current commit, so uncommitted changes aren't in it. The container starts as root only to hand the server its user (uid 1000) and three capabilities it needs to start and stop agent workers as `colmena-worker` (uid 1001). Before Falcon starts, `bin/colmena prepare` creates the database on the new volume and runs every migration; it does the same on every later boot (a no-op when nothing is pending). kamal-proxy sends traffic once `/up` answers 200; until the database is ready it answers 503 (`Migrations pending` or `Database unavailable`).

Then find the setup token in the logs:

    bin/kamal app logs | grep "Colmena setup"

    Colmena setup: open /setup and paste this token: cst_…

Open `https://<your host>/setup`, paste it and create the owner account (see the [user guide](user-guide.md#first-setup)). The token is printed only while no account exists, and a restart prints a new one.

After setup:

1. In Team and settings → Instance, set the **public URL** (`https://<your host>`). Webhook URLs and invitation links use it, and OAuth MCP servers need it.
2. Run doctor as the server runs (next section) and fix every FAIL.
3. Check that responses carry `Strict-Transport-Security` and that the `__Host-colmena` cookie arrives with `Secure`.
4. Confirm you saved `COLMENA_KEY`: tick "I've saved a copy of COLMENA_KEY" in Team, Instance.

## One-off commands

`kamal app exec` runs as root, and Kamal 2.12 has no `--user`. Start each command with `setpriv`, so it runs as the server does.

**Doctor** starts a test worker, so it needs the server's capabilities too:

    bin/kamal app exec "setpriv --reuid=1000 --regid=1000 --init-groups --inh-caps=+setuid,+setgid,+kill --ambient-caps=+setuid,+setgid,+kill --securebits=+noroot,+noroot_locked -- bin/colmena doctor"

It prints one line per check (`ok`, `FAIL` or `todo`) with the sandbox's reasons, and exits 1 when a check fails. Run as root it checks root's view instead. Run as uid 1000 without the capabilities, its workers row is a to do that prints the full command. Start it with `env COLMENA_LOCALE=es` for Spanish. Owners and maintainers see the same checks, without server paths, at `/doctor`.

**Commands that write files** (a backup) need only the user, or they leave root-owned files the server can't read:

    bin/kamal app exec --reuse "setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena backup"

**A password reset link** for someone locked out (the owner, usually) writes the database, so it runs as uid 1000 too:

    bin/kamal app exec --reuse "setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena reset-password <email>"

It prints only the link, built from the public URL in Team → Instance (or pass `--base https://colmena.example.com`), and exits 64 when there is neither, 1 for an email that isn't an active person. Send the link to the person: it works once, for 60 minutes, and replaces any older link. Two-step sign-in is unchanged: after setting a password they still enter their authenticator code or a recovery code.

`bin/kamal console` opens IRB with the app loaded (an alias in `config/deploy.yml`), and `bin/kamal logs` follows the logs.

## Backups

Every night at 03:00 in the owner's time zone, Colmena writes `colmena-<UTC time>.tar.gz` to `/colmena/backups` and keeps the last 7. An archive holds the database, the uploaded packages and a `BACKUP.txt`; never `COLMENA_KEY` or the session secret. Doctor shows the last copy and fails when it is older than 26 hours; a failed backup logs `backup.failed`.

Take one now with the `bin/colmena backup` command above. It prints the archive's name and size, or only the error class. Copy archives off the server with `docker cp` or from the `colmena_backups` volume.

### Restore

1. Stop the app: `bin/kamal app stop`.
2. On the host, extract the archive into the `colmena_storage` volume: its `colmena.sqlite3` becomes `storage/colmena.sqlite3` (delete any `colmena.sqlite3-wal` and `-shm` left there), and `storage/packages/` replaces the packages directory. Keep the files owned by uid 1000.
3. Make sure `COLMENA_KEY` is the key the backup was taken with.
4. Start the app: `bin/kamal app boot`. Runs that were in flight are finished as interrupted. Archives leave out the installed agents, so the server installs each active one again from its stored package, one at a time and without a new approval. That needs a connection to the gem sources; until an agent is installed its runs stay queued, and Doctor names the ones that can't be.

### Litestream (optional)

To also stream the database continuously to S3-compatible storage: uncomment the `litestream` accessory in `config/deploy.yml` and put your bucket in its `cmd`; uncomment `LITESTREAM_ACCESS_KEY_ID` and `LITESTREAM_SECRET_ACCESS_KEY` in `.kamal/secrets` and export them; set `COLMENA_LITESTREAM_URL` in the app's `env.clear`; then

    bin/kamal accessory boot litestream
    bin/kamal deploy

Doctor then adds "also streamed with Litestream" (it reads the setting; it doesn't check the replica). The nightly archives keep running, and they carry the packages, which Litestream doesn't. The stream carries the database as it is on disk: encrypted columns stay encrypted, but everything else (names, run payloads and results) reaches the bucket in plaintext, so use a private bucket with server-side encryption. Pin the accessory image to a digest before you rely on it.

## Rotating COLMENA_KEY

1. Generate a new key. Set `COLMENA_PREVIOUS_KEY` to the old key and `COLMENA_KEY` to the new one. Add `COLMENA_PREVIOUS_KEY` to `.kamal/secrets` and to `env.secret` in `config/deploy.yml` (neither lists it by default), export both, and deploy:

       bin/kamal deploy

   While `COLMENA_PREVIOUS_KEY` is set, the old key still decrypts existing rows. Doctor shows a to do until you finish.

2. Re-encrypt every row with the new key:

       bin/kamal app exec --reuse "setpriv --reuid=1000 --regid=1000 --init-groups bin/colmena rotate-key"

   It prints `Re-encrypted N rows. Remove COLMENA_PREVIOUS_KEY and redeploy.` Any failure rolls everything back and prints only the error class.

3. Remove `COLMENA_PREVIOUS_KEY` from both files and redeploy. Save the new key, and tick the key backup again in Team, Instance: rotation clears it.

What else changes with the key: the digests of sessions, API tokens, invitation links and recovery codes are keyed with `COLMENA_KEY`, and they aren't rotated. From the first deploy with the new key, everyone is signed out, API tokens stop working (create new ones for CI), pending invitations need to be sent again, and existing recovery codes no longer work.

## Upgrades

    git pull
    bin/kamal deploy

Pending migrations run before the new server starts. A deploy restarts the server, so runs that were running or waiting in the Inbox finish as **interrupted** (logged as `runs.interrupted status=server_restart`); queued runs wait and start on the new server. Check the Inbox and Runs before you deploy.

The image has one Ruby (4.0.10, from `.ruby-version`). Packages whose `runtime.ruby` doesn't include it are refused at install.

To check a `Dockerfile` change before deploying, build exactly what Kamal will see:

    git archive HEAD | docker build -t colmena:check -

## Development: reaching a local instance through a tunnel

To test webhooks from outside services, or OAuth MCP servers, against `bin/dev` on your machine, give it a public HTTPS address with a tunnel. Calls to remote MCP servers go out from Colmena and need no tunnel. These steps use Cloudflare Tunnel (`cloudflared`); ngrok and Tailscale Funnel work the same way for Colmena.

**A quick tunnel** needs no account. Its address changes every time it starts:

    brew install cloudflared
    cloudflared tunnel --url http://localhost:4015   # prints https://<random>.trycloudflare.com

**A named tunnel** keeps one address, which matters once webhook URLs are registered with GitHub, Stripe or Linear. It needs a domain whose DNS is on Cloudflare. With `example.com` there, and `colmena-local.example.com` as the address:

    cloudflared tunnel login                                         # pick example.com in the browser
    cloudflared tunnel create colmena-local                              # prints the tunnel's UUID
    cloudflared tunnel route dns colmena-local colmena-local.example.com # creates the CNAME

Then `~/.cloudflared/config.yml`, with that UUID:

    tunnel: colmena-local
    credentials-file: /Users/<you>/.cloudflared/<UUID>.json

    ingress:
      - hostname: colmena-local.example.com
        service: http://localhost:4015
      - service: http_status:404

Run the tunnel, and start Colmena with the tunnel's host name allowed (any other `Host` gets a blank 403, logged as `event=host.refused`):

    cloudflared tunnel run colmena-local
    COLMENA_HOSTS=localhost,colmena-local.example.com mise exec -- bin/dev

Open `https://colmena-local.example.com` and, in Team and settings → Instance, set the public URL to it: webhook URLs and invitation links use it, and OAuth MCP servers need it to be `https`.

The tunnel puts a development instance on the internet:

- Finish setup before you start the tunnel: until the first account exists, anyone with the setup token can claim the instance.
- Development mode reads `.env`, and has no HTTPS-only cookie or HSTS. Keep it to test data.
- To restrict it, put Cloudflare Access in front of the host name, with a bypass for `/hooks/*` so webhooks, which carry their own signatures, still arrive.
- Run the tunnel only while you test. Use a different tunnel and host name from production's: a second machine running the same tunnel takes part of its requests.
