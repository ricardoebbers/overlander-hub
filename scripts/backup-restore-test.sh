#!/usr/bin/env bash
# Overlander backup restore test (#132), run on the owner's laptop (infra/README.md).
# Decrypts one day's backup, restores it into a throwaway PostgreSQL 17 running
# in Docker, prints a few row counts, then removes the container and every
# decrypted byte. Production (Fly, the cluster, the bucket) is never touched.
#
# Usage: scripts/backup-restore-test.sh YYYY-MM-DD.dump.cms KEY
#   KEY is the path of backup-key.pem, or a 1Password reference to it such as
#   op://VAULT/Overlander-hub/backup-key.pem (needs the `op` CLI, signed in);
#   with a reference the key never lands on disk.
# Needs: OpenSSL 3 (macOS: brew install openssl@3, first on PATH) and Docker.
set -euo pipefail

usage="usage: $0 YYYY-MM-DD.dump.cms KEY"
encrypted=${1:?$usage}
key=${2:?$usage}

[[ -f $encrypted ]] || { echo "no such file: $encrypted" >&2; exit 1; }
# OpenSSL 3 or newer: 1.1 cannot read AES-GCM CMS, and LibreSSL has no cms.
openssl version | grep -Eq '^OpenSSL ([3-9]|[1-9][0-9])\.' ||
  { echo "needs OpenSSL 3, found: $(openssl version) (macOS: brew install openssl@3)" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "needs Docker, running" >&2; exit 1; }

scratch=$(mktemp -d)
box=overlander-restore-test-$$
tidy() {
  docker rm -f "$box" >/dev/null 2>&1 || true
  rm -rf "$scratch"
}
trap tidy EXIT

# All server calls go over TCP: the image's first-start server listens only on
# the socket, so a TCP answer means the real server is up.
db() { docker exec -e PGPASSWORD=restore "$box" "$@" -h 127.0.0.1 -U postgres; }

echo "1/4 decrypting $encrypted"
if [[ $key == op://* ]]; then
  openssl cms -decrypt -binary -inform DER -inkey <(op read "$key") -in "$encrypted" -out "$scratch/db.dump"
else
  openssl cms -decrypt -binary -inform DER -inkey "$key" -in "$encrypted" -out "$scratch/db.dump"
fi

echo "2/4 starting a throwaway PostgreSQL 17"
docker run -d --name "$box" -e POSTGRES_PASSWORD=restore postgres:17 >/dev/null
for _ in $(seq 1 60); do
  db psql -q -c 'select 1' >/dev/null 2>&1 && break
  sleep 1
done
db psql -q -c 'select 1' >/dev/null
docker cp "$scratch/db.dump" "$box:/tmp/db.dump"

echo "3/4 restoring"
db createdb overlander
db pg_restore --no-owner --no-privileges --exit-on-error -d overlander /tmp/db.dump

echo "4/4 checking"
db psql -d overlander -v ON_ERROR_STOP=1 -A -F ': ' -t -c "
  select 'newest migration', max(version)::text from schema_migrations
  union all select 'people', count(*)::text from users
  union all select 'trips', count(*)::text from trips
  union all select 'trip days', count(*)::text from trip_days
  union all select 'stops', count(*)::text from trip_stops
  union all select 'stays', count(*)::text from trip_lodgings
  union all select 'documents', count(*)::text from trip_documents
  union all select 'readings', count(*)::text from readings
  union all select 'newest trip change (UTC)', max(updated_at)::text from trips"

echo "Restore OK. The container and the decrypted dump are being removed now."
