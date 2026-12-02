#!/usr/bin/env bash
# Tests for changed-areas.sh: each case is a list of paths and the expected output.
set -euo pipefail
script="$(dirname "$0")/changed-areas.sh"
failures=0

check() {
  local name="$1" expected="$2" input="$3" actual
  actual="$(printf '%s' "$input" | "$script" | tr '\n' ' ' | sed 's/ $//')"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected [$expected], got [$actual]"
    failures=$((failures + 1))
  fi
}

check "docs only" "hub=false server=false browser=false" $'README.md\ndocs/adr/0002-deploy-on-fly.md\nCHANGELOG.md\nserver/README.md\nLICENSE'
check "nothing" "hub=false server=false browser=false" ""
check "server code" "hub=false server=true browser=true" $'server/lib/overlander/trips.ex'
check "server e2e only" "hub=false server=false browser=true" $'server/e2e/tests/trips.spec.js'
check "hub code" "hub=true server=false browser=false" $'hub/lib/hub/uplink.ex'
check "contracts" "hub=true server=true browser=false" $'contracts/message.schema.json'
check "contract examples" "hub=true server=true browser=false" $'contracts/examples/message/valid/obd-snapshot.json'
check "ci workflow" "hub=true server=true browser=false" $'.github/workflows/ci.yml'
check "hub replay script" "hub=true server=true browser=false" $'scripts/replay-e2e.sh'
check "e2e workflow" "hub=false server=false browser=true" $'.github/workflows/e2e.yml'
check "this script" "hub=true server=true browser=true" $'.github/scripts/changed-areas.sh'
check "fly config" "hub=false server=true browser=false" $'infra/fly/server.toml'
check "pi playbook" "hub=false server=false browser=false" $'infra/ansible/pi.yml'
check "infra and scripts only" "hub=false server=false browser=false" $'infra/README.md\nscripts/check-trip-words.sh\n.pre-commit-config.yaml'
check "mixed docs and hub" "hub=true server=false browser=false" $'docs/README.md\nhub/mix.exs'
check "server markdown inside priv" "hub=false server=false browser=false" $'server/AGENTS.md'

exit "$failures"
