# Build a production release of the Acta API (plan-server S0.2).
FROM hexpm/elixir:1.18.4-erlang-28.0.1-debian-bookworm-slim AS build

RUN apt-get update -y && apt-get install -y build-essential git ca-certificates && apt-get clean

WORKDIR /build

# Cache deps: copy manifests first.
COPY mix.exs mix.lock ./
RUN mix local.hex --force && mix local.rebar --force && mix deps.get --only prod

COPY lib lib
COPY priv priv
COPY config config

ENV MIX_ENV=prod
RUN mix compile

# Release does not need secrets at build time; runtime.exs reads env vars.
RUN mix release

# Runtime image.
FROM debian:bookworm-slim AS app

RUN apt-get update -y && apt-get install -y libstdc++6 openssl libncurses5 locales curl ca-certificates && apt-get clean && rm -f /var/lib/apt/lists/*/*

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8

WORKDIR /app
COPY --from=build /build/_build/prod/rel/acta ./

ENV PHX_SERVER=true
EXPOSE 4000

# Migrate at boot, then serve; healthcheck is GET /healthz.
CMD ["sh", "-c", "bin/acta eval 'Acta.Release.migrate' && exec bin/acta start"]
