# syntax=docker/dockerfile:1
# Colmena process image. The server runs as colmena (uid 1000) and starts each package's worker
# as colmena-worker (uid 1001, group colmena-worker). The server is also in colmena-worker, so
# both reach what Workers::Launch.share hands over (socket directory, the runtime's bundle and
# tmp); the worker is not in colmena, so the server's own files stay out of its reach. One Ruby
# (4.1.0, as .ruby-version): the Installer refuses packages that need another.

ARG RUBY_VERSION=4.1.0
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /colmena

# build-essential stays in the runtime image: a package's `bundle install` builds native
# extensions (json, through faraday, in every package that uses ruby_llm).
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential curl libsqlite3-0 && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

ENV RACK_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="assets:development:test"

FROM base AS build

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y git libclang-dev libssl-dev libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Rust, with libclang above, compiles mxc: its ready-made builds stop at Ruby 4.0. Remove both when
# a version we can use ships one for 4.1. Debian's own Rust is too old for it.
COPY --from=docker.io/library/rust:1.100.1-slim-trixie /usr/local/rustup /usr/local/rustup
COPY --from=docker.io/library/rust:1.100.1-slim-trixie /usr/local/cargo /usr/local/cargo
ENV RUSTUP_HOME="/usr/local/rustup" CARGO_HOME="/usr/local/cargo" PATH="/usr/local/cargo/bin:$PATH"

# The Tailwind standalone CLI has its own group, assets: install it to build the stylesheet, then
# drop everything outside the production groups.
COPY Gemfile Gemfile.lock ./
RUN BUNDLE_WITHOUT="development:test" bundle install

COPY . .

# The intake cell spawns `nexo-pack intake` in nexo_pack's own bundle (app/intake/cell.rb), and
# the LLM review runs in colmena-review's, so install both after `bundle clean`, which would
# remove gems the app's lockfile doesn't list.
RUN BUNDLE_WITHOUT="development:test" bundle exec rake assets:build && \
    bundle clean --force && \
    BUNDLE_GEMFILE=gems/nexo_pack/Gemfile BUNDLE_WITHOUT="test" bundle install && \
    BUNDLE_GEMFILE=gems/colmena-review/Gemfile BUNDLE_WITHOUT="test" bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git

FROM base

LABEL org.opencontainers.image.source="https://github.com/maquina-app/colmena" \
      org.opencontainers.image.title="Colmena" \
      org.opencontainers.image.description="Your team's agents, at home. Runs on ONCE, Kamal or any Docker host." \
      org.opencontainers.image.licenses="MIT"

COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /colmena /colmena

# storage is traversable but not listable by others; runtimes (installed packages) is readable
# by the worker's group, and setgid so every runtime inherits that group. backups
# (COLMENA_BACKUPS, the colmena_backups volume) is the server's alone.
RUN groupadd --system --gid 1000 colmena && \
    groupadd --system --gid 1001 colmena-worker && \
    useradd colmena --uid 1000 --gid 1000 --groups colmena-worker --create-home --shell /bin/bash && \
    useradd colmena-worker --system --uid 1001 --gid 1001 --no-create-home --shell /usr/sbin/nologin && \
    mkdir -p storage/runtimes backups log tmp && \
    chown -R colmena:colmena storage backups log tmp && \
    chown colmena:colmena-worker storage/runtimes && \
    chmod 0711 storage && \
    chmod 2750 storage/runtimes && \
    chmod 0700 backups

ENV COLMENA_WORKER_USER="colmena-worker"

# The commit this image was built from, shown after the version (lib/colmena/version.rb).
ARG REVISION=""
ENV COLMENA_REVISION="${REVISION}"

# ONCE (https://github.com/basecamp/once) calls /hooks around its backups. The entrypoint prepares
# the volume ONCE mounts at /storage and does nothing elsewhere; lib/colmena/once.rb maps its settings.
COPY hooks /hooks
ENTRYPOINT ["/colmena/bin/docker-entrypoint"]

# The container starts as root only to hand the server, as uid 1000 with its groups, exactly
# CAP_SETUID, CAP_SETGID and CAP_KILL (ambient): Workers::Launch needs the first two for `setpriv`
# to colmena-worker and the third to stop a worker, a process of another user. The worker,
# started with --inh-caps=-all, keeps none (bin/colmena doctor shows the check).
# noroot securebits: even a switch to uid 0 regains no capabilities. umask 027: nothing the
# server writes (the database included) is readable by others. `kamal app exec` runs as root
# (Kamal 2.12 has no --user): start the command with `setpriv --reuid=1000 --regid=1000
# --init-groups` when it writes files the server must own (README, Backups), and add this line's
# --inh-caps, --ambient-caps and --securebits when it starts workers (bin/colmena doctor: README,
# Isolation; without them its workers row is a to do naming that command). Before Falcon,
# `bin/colmena prepare` creates and migrates the database as that same user (a no-op when nothing
# is pending), so a fresh volume or a deploy with new migrations is ready before /up is asked.
EXPOSE 80
CMD ["setpriv", "--reuid=1000", "--regid=1000", "--init-groups", "--inh-caps=+setuid,+setgid,+kill", "--ambient-caps=+setuid,+setgid,+kill", \
     "--securebits=+noroot,+noroot_locked", "--", "sh", "-c", "umask 027 && bin/colmena prepare && exec bundle exec falcon host falcon.rb"]
