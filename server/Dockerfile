# Production image of the server: a release built in one stage, run from a
# slim Debian in the next. Based on `mix phx.gen.release --docker`.
#
# Builder tags: https://hub.docker.com/r/hexpm/elixir/tags (Elixir and OTP must
# match the versions CI tests with). Keep builder and runner on the same Debian.
#
# The build context is the repository root, because the server compiles the
# shared contract in contracts/:
#
#   docker build -f server/Dockerfile -t overlander-server .
#
# Runtime environment: see "Production image" in server/README.md.

ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=28.5.0.9
ARG DEBIAN_VERSION=trixie-20261123-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="docker.io/debian:${DEBIAN_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

# git fetches the heroicons, Leaflet and daisyui dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git \
  && rm -rf /var/lib/apt/lists/*

# Same layout as the repository, so ../contracts resolves as in development.
WORKDIR /src/server

RUN mix local.hex --force \
  && mix local.rebar --force

ENV MIX_ENV="prod"

COPY server/mix.exs server/mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# Compile-time config comes before the dependencies, so a change to it
# recompiles them.
COPY server/config/config.exs server/config/${MIX_ENV}.exs config/
RUN mix deps.compile

RUN mix assets.setup

COPY contracts/message.schema.json contracts/trip.schema.json contracts/restart.schema.json \
  contracts/restart-reply.schema.json /src/contracts/
COPY server/priv priv

COPY server/lib lib

RUN mix compile

COPY server/assets assets

RUN mix assets.deploy

# runtime.exs is read at boot, so changing it needs no recompile
COPY server/config/runtime.exs config/

COPY server/rel rel
RUN mix release

FROM ${RUNNER_IMAGE} AS final

# postgresql-client and openssl: the daily database backup (Overlander.Backup)
# runs pg_dump and encrypts with openssl. pg_dump must be at least as new as
# the database server (Debian trixie ships 17).
RUN apt-get update \
  && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 locales ca-certificates postgresql-client \
  && rm -rf /var/lib/apt/lists/*

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
  && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

ENV MIX_ENV="prod"

COPY --from=builder --chown=nobody:root /src/server/_build/${MIX_ENV}/rel/overlander ./

USER nobody

# Fly runs the release command with this same image: /app/bin/migrate
CMD ["/app/bin/server"]
