# The hub's release for the Pi: built in Debian with the same Elixir and OTP as
# the server's image (server/Dockerfile), exported as one tarball. Raspberry Pi
# OS is Debian, so the release runs there with its bundled ERTS. CI builds it on
# an arm64 runner (.github/workflows/hub-release.yml); on another machine pass
# --platform linux/arm64.
#
# The build context is the repository root, because the hub compiles the shared
# contract in contracts/:
#
#   docker build -f hub/Dockerfile --output type=local,dest=out .
#
# leaves out/hub.tar.gz.

ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=28.5.0.9
ARG DEBIAN_VERSION=trixie-20261123-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

# A C compiler in case exqlite has no precompiled NIF for the platform.
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential \
  && rm -rf /var/lib/apt/lists/*

# Same layout as the repository, so ../contracts resolves as in development.
WORKDIR /src/hub

RUN mix local.hex --force \
  && mix local.rebar --force

ENV MIX_ENV="prod"

COPY hub/mix.exs hub/mix.lock ./
RUN mix deps.get --only $MIX_ENV

COPY hub/config config
RUN mix deps.compile

COPY contracts/message.schema.json contracts/restart.schema.json contracts/restart-reply.schema.json /src/contracts/
COPY hub/priv/replay priv/replay
COPY hub/lib lib
COPY hub/rel rel
RUN mix release \
  && cp _build/prod/hub-*.tar.gz /hub.tar.gz

FROM scratch AS release
COPY --from=builder /hub.tar.gz /
