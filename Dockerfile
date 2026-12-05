# syntax=docker/dockerfile:1
# Colmena process image. The Technical Guide's final image ships Ruby 4.0 and 4.1 via mise
# and a separate colmena-worker user for package workers; both arrive with the workers.

ARG RUBY_VERSION=4.0.10
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /colmena

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y curl libsqlite3-0 && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

ENV RACK_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test"

FROM base AS build

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# The Tailwind standalone CLI lives in the development group: install it to build the
# stylesheet, then drop everything outside the production groups.
COPY Gemfile Gemfile.lock ./
RUN BUNDLE_WITHOUT="test" bundle install

COPY . .

# The intake cell spawns `nexo-pack intake` in nexo_pack's own bundle (app/intake/cell.rb), so
# install it after `bundle clean`, which would remove gems the app's lockfile doesn't list.
RUN BUNDLE_WITHOUT="test" bundle exec rake assets:build && \
    bundle clean --force && \
    BUNDLE_GEMFILE=gems/nexo_pack/Gemfile BUNDLE_WITHOUT="test" bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git

FROM base

COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /colmena /colmena

RUN groupadd --system --gid 1000 colmena && \
    useradd colmena --uid 1000 --gid 1000 --create-home --shell /bin/bash && \
    mkdir -p storage log tmp && \
    chown -R colmena:colmena storage log tmp
USER 1000:1000

EXPOSE 80
CMD ["bundle", "exec", "falcon", "host", "falcon.rb"]
