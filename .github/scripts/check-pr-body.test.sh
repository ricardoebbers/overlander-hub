#!/usr/bin/env bash
# Tests for check-pr-body.sh: each case is a PR description and whether it passes.
set -euo pipefail
script="$(dirname "$0")/check-pr-body.sh"
failures=0

check() {
  local name="$1" expected="$2" body="$3" actual
  if printf '%s' "$body" | "$script" >/dev/null 2>&1; then actual=pass; else actual=fail; fi
  if [[ "$actual" == "$expected" ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected $expected, got $actual"
    failures=$((failures + 1))
  fi
}

left=$'\n## Left out or not verified\n\nNothing.\n'

check "steps named" pass $'## Smallest change\n\n- `Overlander.Release`: step 5, no release task exists; Mix is not in the release.\n- health check on `/sign-in`: step 2, an existing public page.\n'"$left"
check "nothing added" pass $'## Smallest change\n\n- Nothing added: docs only.\n'"$left"
check "CRLF from the web editor" pass $'## Smallest change\r\n\r\n- Nothing added: docs only.\r\n\r\n## Left out or not verified\r\n\r\nNothing.\r\n'
check "star bullets, any case" pass $'## Smallest change\n\n* new column: Step 5, nothing stores it today.\n'"$left"
check "details under an item" pass $'## Smallest change\n\n- `Overlander.Release`: step 5, no task exists.\n  - drops `rollback/2` (no caller)\n'"$left"
check "heading with trailing space and capitals" pass $'## Smallest Change  \n\n- Nothing added: docs only.\n'"$left"
check "code block in the section" pass $'## Smallest change\n\n- check on `/sign-in`: step 2, a public page.\n\n```toml\n- path = "/sign-in"\n```\n'"$left"
check "item only in a code block" fail $'## Smallest change\n\n```\n- a: step 2, x.\n```\n'"$left"
check "section missing" fail $'## What changes\n\nStuff.\n'"$left"
check "only the template hint" fail $'## Smallest change\n\n<!-- - <what>: step N, <why steps before it do not cover it> -->\n'"$left"
check "item without a step" fail $'## Smallest change\n\n- `GET /healthz`: Fly needs it.\n'"$left"
check "one good, one without a step" fail $'## Smallest change\n\n- a: step 2, exists.\n- b: because.\n'"$left"
check "step out of range" fail $'## Smallest change\n\n- a: step 6, whatever.\n'"$left"
check "nothing added without a reason" fail $'## Smallest change\n\n- Nothing added:\n'"$left"
check "nothing added next to items" fail $'## Smallest change\n\n- Nothing added: hm.\n- a: step 5, new.\n'"$left"
check "left out missing" fail $'## Smallest change\n\n- Nothing added: docs only.\n'
check "left out only a hint" fail $'## Smallest change\n\n- Nothing added: docs only.\n\n## Left out or not verified\n\n<!-- risks -->\n'
check "empty body" fail ""

exit "$failures"
