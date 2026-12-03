#!/usr/bin/env bash
# Tests for backup-restore-test.sh against a made-up backup: a throwaway key
# pair, and a dump of only the tables the script reads, encrypted with the
# same openssl flags as Overlander.Backup. Needs Docker and OpenSSL 3.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/backup-restore-test.sh"
migrations="$here/../server/priv/repo/migrations"
failures=0

work=$(mktemp -d)
seed=overlander-restore-fixture-$$
finish() {
  docker rm -f "$seed" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT

ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# Every table the script counts exists in the app's migrations, so a rename
# shows up here and not only on the laptop on the day of a restore
# (schema_migrations is Ecto's own).
while read -r table; do
  if grep -rqE "create table\(:$table\b" "$migrations"; then
    ok "table $table is in the migrations"
  else
    fail "table $table, which the script counts, is not in server/priv/repo/migrations"
  fi
done < <(grep -oE 'from [a-z_]+' "$script" | awk '{print $2}' | grep -vx schema_migrations | sort -u)

# The made-up backup. pg_dump runs in the same PostgreSQL 17 image the script restores into.
docker run -d --name "$seed" -e POSTGRES_PASSWORD=seed postgres:17 >/dev/null
for _ in $(seq 1 60); do
  docker exec -e PGPASSWORD=seed "$seed" psql -h 127.0.0.1 -U postgres -q -c 'select 1' >/dev/null 2>&1 && break
  sleep 1
done
docker exec -e PGPASSWORD=seed "$seed" psql -h 127.0.0.1 -U postgres -q -v ON_ERROR_STOP=1 -c "
  create table schema_migrations (version bigint primary key);
  insert into schema_migrations values (20990101000000);
  create table users (id bigserial primary key);
  create table trips (id bigserial primary key, updated_at timestamp not null);
  insert into trips (updated_at) values ('2099-01-01 12:00:00');
  create table trip_days (id bigserial primary key);
  create table trip_stops (id bigserial primary key);
  create table trip_lodgings (id bigserial primary key);
  create table trip_documents (id bigserial primary key);
  create table readings (id bigserial primary key);"
docker exec -e PGPASSWORD=seed "$seed" pg_dump -h 127.0.0.1 -U postgres --format=custom --file /tmp/db.dump postgres
docker cp "$seed:/tmp/db.dump" "$work/db.dump"
docker rm -f "$seed" >/dev/null

openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=restore-test -days 1 \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=someone-else -days 1 \
  -keyout "$work/other-key.pem" -out /dev/null 2>/dev/null
openssl cms -encrypt -binary -stream -aes-256-gcm -recip "$work/cert.pem" \
  -keyopt rsa_padding_mode:oaep -outform DER -in "$work/db.dump" -out "$work/2099-01-01.dump.cms"
rm "$work/db.dump"

# Stand-in for the 1Password CLI: `op read <ref>` prints the key.
mkdir "$work/bin"
printf '#!/bin/sh\ncat %q\n' "$work/key.pem" >"$work/bin/op"
chmod +x "$work/bin/op"

# Runs the script with its own TMPDIR; afterwards nothing may be left behind.
run() {
  local name="$1" expect_status="$2" expect_text="$3" output status
  shift 3
  mkdir "$work/tmp"
  set +e
  output="$(TMPDIR="$work/tmp" PATH="$work/bin:$PATH" "$script" "$@" 2>&1)"
  status=$?
  set -e
  if { [[ $expect_status == 0 ]] && ((status != 0)); } || { [[ $expect_status != 0 ]] && ((status == 0)); }; then
    fail "$name: exit $status"
    echo "$output"
  elif [[ $output != *"$expect_text"* ]]; then
    fail "$name: no [$expect_text] in output"
    echo "$output"
  elif [[ -n "$(ls -A "$work/tmp")" ]]; then
    fail "$name: left files in TMPDIR"
  elif docker ps -a --format '{{.Names}}' | grep -q '^overlander-restore-test-'; then
    fail "$name: left a container"
  else
    ok "$name"
  fi
  rm -rf "$work/tmp"
}

run "restores with a key file" 0 $'trips: 1\ntrip days: 0' "$work/2099-01-01.dump.cms" "$work/key.pem"
run "restores with a 1Password reference" 0 "newest migration: 20990101000000" \
  "$work/2099-01-01.dump.cms" "op://Test/Overlander-hub/backup-key.pem"
run "refuses another key, leaving nothing" 1 "Error decrypting" "$work/2099-01-01.dump.cms" "$work/other-key.pem"
run "refuses a missing file" 1 "no such file" "$work/nope.dump.cms" "$work/key.pem"

if ((failures > 0)); then
  echo "$failures failed"
  exit 1
fi
