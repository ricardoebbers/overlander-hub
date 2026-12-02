#!/usr/bin/env bash
# Runs the browser journeys against a throwaway server: own database, own port,
# no MQTT. Extra arguments go to `playwright test` (e.g. --project desktop).
set -euo pipefail

e2e_dir="$(cd "$(dirname "$0")" && pwd)"
server_dir="$(dirname "$e2e_dir")"

export MIX_ENV=dev LANG="${LANG:-C.UTF-8}" LC_ALL="${LC_ALL:-C.UTF-8}"
export DB_NAME="${E2E_DB_NAME:-overlander_e2e}" PORT="${E2E_PORT:-4100}" MQTT_INGEST=false
if [[ "$DB_NAME" == "overlander_dev" ]]; then
  echo "refusing to run e2e against the dev database" >&2
  exit 1
fi

cd "$server_dir"
mix ecto.drop --force-drop --quiet
mix ecto.create --quiet
mix ecto.migrate --quiet
invite="$(mix overlander.invite_owner | tail -n 1)"

rm -rf "$e2e_dir/artifacts" "$e2e_dir/test-results" "$e2e_dir/.auth"
mix phx.server >"$e2e_dir/server.log" 2>&1 &
server_pid=$!
trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true' EXIT

for _ in $(seq 1 120); do
  curl -sf -o /dev/null "http://localhost:$PORT/sign-in" && break
  sleep 1
done
curl -sf -o /dev/null "http://localhost:$PORT/sign-in" || { tail -n 40 "$e2e_dir/server.log" >&2; exit 1; }

cd "$e2e_dir"
E2E_BASE_URL="http://localhost:$PORT" E2E_OWNER_INVITE="$invite" npx playwright test "$@"
