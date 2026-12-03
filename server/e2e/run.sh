#!/usr/bin/env bash
# Runs the browser journeys against a throwaway server: own database, own port,
# no hub. Extra arguments go to `playwright test` (e.g. --project desktop).
#
# With E2E_IMAGE set (e.g. E2E_IMAGE=overlander-server), the server is that
# production image instead of `mix phx.server`: migrations run through the
# release command and the owner invite comes from the running release. The
# container uses host networking to reach PostgreSQL on localhost.
set -euo pipefail

e2e_dir="$(cd "$(dirname "$0")" && pwd)"
server_dir="$(dirname "$e2e_dir")"

export MIX_ENV=dev LANG="${LANG:-C.UTF-8}" LC_ALL="${LC_ALL:-C.UTF-8}"
export DB_NAME="${E2E_DB_NAME:-overlander_e2e}" PORT="${E2E_PORT:-4100}"
# Address search goes to a fake Nominatim that the journeys start on this port.
export NOMINATIM_URL="http://127.0.0.1:$((PORT + 1000))/search"
# Notifications go to a fake Pushover that the alerts journey starts on the next port.
export PUSHOVER_URL="http://127.0.0.1:$((PORT + 1001))/1/messages.json" PUSHOVER_APP_TOKEN=e2e-fake-token
# And Telegram to a fake Bot API that the Telegram journey starts on the one after.
export TELEGRAM_URL="http://127.0.0.1:$((PORT + 1002))" TELEGRAM_BOT_TOKEN=e2e-fake-token
# And the road between stops to a fake OSRM that the dashboard journey starts on the next.
export OSRM_URL="http://127.0.0.1:$((PORT + 1003))"
# And Google Maps short links to a fake short-link host that the Maps link journey starts on the next.
export MAPS_SHORT_LINK_URL="http://127.0.0.1:$((PORT + 1004))"
# And OpenStreetMap places (towns along a planned road, a night's stays and help) to a fake Overpass API that the trip plan and night lookup journeys start on the next.
export OVERPASS_URL="http://127.0.0.1:$((PORT + 1005))/api/interpreter"
# An unanswered critical alert moves on after "a minute" of 5 seconds (dev only:
# an E2E_IMAGE run waits real minutes).
export ESCALATION_MINUTE_MS=5000
if [[ "$DB_NAME" == "overlander_dev" ]]; then
  echo "refusing to run e2e against the dev database" >&2
  exit 1
fi
image="${E2E_IMAGE:-}"
container=overlander-e2e

cd "$server_dir"
mix ecto.drop --force-drop --quiet
mix ecto.create --quiet
rm -rf "$e2e_dir/artifacts" "$e2e_dir/test-results" "$e2e_dir/.auth"

if [[ -z "$image" ]]; then
  mix ecto.migrate --quiet
  invite="$(mix overlander.invite_owner | tail -n 1)"
  # A phone token for the token list journey; the raw value is the 43-character line.
  ingest_token="$(mix overlander.ingest_token.create "Telefone de teste" iphone | grep -E '^[A-Za-z0-9_-]{43}$')"

  mix phx.server >"$e2e_dir/server.log" 2>&1 &
  server_pid=$!
  trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true' EXIT
else
  docker rm -f "$container" >/dev/null 2>&1 || true
  # Throwaway secret: this database and its sessions are dropped on the next run.
  run_env=(
    -e "DATABASE_URL=ecto://postgres:postgres@localhost/$DB_NAME"
    -e "SECRET_KEY_BASE=$(head -c 48 /dev/urandom | base64 | tr -d '\n')"
    -e "PUBLIC_URL=http://localhost:$PORT"
    -e "PORT=$PORT"
    -e "NOMINATIM_URL=$NOMINATIM_URL"
    -e "PUSHOVER_URL=$PUSHOVER_URL"
    -e "PUSHOVER_APP_TOKEN=$PUSHOVER_APP_TOKEN"
    -e "TELEGRAM_URL=$TELEGRAM_URL"
    -e "TELEGRAM_BOT_TOKEN=$TELEGRAM_BOT_TOKEN"
    -e "OSRM_URL=$OSRM_URL"
    -e "MAPS_SHORT_LINK_URL=$MAPS_SHORT_LINK_URL"
    -e "OVERPASS_URL=$OVERPASS_URL"
  )
  # shortcut: host networking reaches localhost PostgreSQL on Linux only, revisit if the image must run e2e on macOS (#54)
  docker run --rm --network host "${run_env[@]}" "$image" /app/bin/migrate >/dev/null
  docker run -d --name "$container" --network host "${run_env[@]}" "$image" >/dev/null
  trap 'docker logs "$container" >"$e2e_dir/server.log" 2>&1 || true; docker rm -f "$container" >/dev/null 2>&1 || true' EXIT
fi

for _ in $(seq 1 120); do
  curl -sf -o /dev/null "http://localhost:$PORT/sign-in" && break
  sleep 1
done
if ! curl -sf -o /dev/null "http://localhost:$PORT/sign-in"; then
  if [[ -n "$image" ]]; then docker logs "$container" >"$e2e_dir/server.log" 2>&1 || true; fi
  tail -n 40 "$e2e_dir/server.log" >&2
  exit 1
fi

if [[ -n "$image" ]]; then
  # Same as `mix overlander.invite_owner`, run inside the release.
  invite="$(docker exec "$container" /app/bin/overlander rpc '
    {:ok, raw, _invite} = Overlander.Accounts.create_owner_invite()
    IO.puts(OverlanderWeb.Endpoint.url() <> "/invite/" <> raw)
  ' | tail -n 1)"
  # Same as `mix overlander.ingest_token.create`, run inside the release.
  ingest_token="$(docker exec "$container" /app/bin/overlander rpc '
    {:ok, raw, _token} = Overlander.Telemetry.IngestTokens.create("Telefone de teste", "iphone")
    IO.puts(raw)
  ' | tail -n 1)"
fi

cd "$e2e_dir"
E2E_BASE_URL="http://localhost:$PORT" E2E_OWNER_INVITE="$invite" E2E_INGEST_TOKEN="$ingest_token" \
  npx playwright test "$@"
