#!/usr/bin/env bash
# Hub -> server end to end with no hardware: starts the server on its own
# database and port, gives the hub an ingest token, plays the made-up trip
# (hub/priv/replay/sample.jsonl, open-ocean coordinates) through the hub's real
# outbox and WebSocket uplink, and passes once the health board shows every
# source of the trip fresh. The steps of CLAUDE.md "End to end without hardware".
#
# REPLAY_DB_NAME (default overlander_replay) and REPLAY_PORT (default 4200)
# keep it apart from dev and from server/e2e/run.sh. The database is dropped
# first.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

export MIX_ENV=dev LANG="${LANG:-C.UTF-8}" LC_ALL="${LC_ALL:-C.UTF-8}"
export DB_NAME="${REPLAY_DB_NAME:-overlander_replay}" PORT="${REPLAY_PORT:-4200}"
if [[ "$DB_NAME" == "overlander_dev" ]]; then
  echo "refusing to run the replay against the dev database" >&2
  exit 1
fi
device=replay-hub
work="$(mktemp -d)"
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "$1" >&2
  for log in server hub; do
    echo "--- $log log (last 40 lines)" >&2
    tail -n 40 "$work/$log.log" >&2 || true
  done
  exit 1
}

cd "$root/hub"
mix compile --quiet

cd "$root/server"
mix ecto.drop --force-drop --quiet
mix ecto.create --quiet
mix ecto.migrate --quiet
token="$(mix overlander.ingest_token.create "Replay hub" "$device" | grep -E '^[A-Za-z0-9_-]{43}$')"

mix phx.server >"$work/server.log" 2>&1 &
pids+=($!)
for _ in $(seq 1 120); do
  curl -sf -o /dev/null "http://localhost:$PORT/sign-in" && break
  sleep 1
done
curl -sf -o /dev/null "http://localhost:$PORT/sign-in" || fail "server did not start on port $PORT"

cd "$root/hub"
HUB_DEVICE_ID="$device" HUB_DATA_DIR="$work/hub" HUB_INGEST_TOKEN="$token" \
  HUB_SERVER_URL="ws://localhost:$PORT/hub/websocket" HUB_REPLAY=sample \
  mix run --no-halt >"$work/hub.log" 2>&1 &
pids+=($!)

# Same tiles as /health (Overlander.Health.snapshot/0), read from the server's
# database by a second node of the app, which does not serve HTTP.
cd "$root/server"
mix run -e '
Logger.configure(level: :info)
want = ~w(hub starlink bluetti obd imu)

check = fn check, tries_left ->
  fresh = for %{status: :fresh, source: s} <- Overlander.Health.snapshot(), do: s

  case want -- fresh do
    [] ->
      IO.puts("health board: #{Enum.join(want, ", ")} fresh")

    [_ | _] when tries_left > 0 ->
      Process.sleep(1_000)
      check.(check, tries_left - 1)

    missing ->
      IO.puts(:stderr, "health board: not fresh after 90 s: #{Enum.join(missing, ", ")}")
      System.halt(1)
  end
end

check.(check, 90)
' || fail "the replayed trip did not reach the health board"
