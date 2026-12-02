#!/usr/bin/env bash
# Reads a pull request description on stdin and fails unless the sections the
# smallest-change rules require (CLAUDE.md) are present and filled in:
#
#   ## Smallest change
#     one "- " item per thing the PR adds, naming the ladder step it stopped at
#     ("step 1" … "step 5"), or a single "- Nothing added: <why>" item.
#   ## Left out or not verified
#     at least one line of text.
#
# HTML comments (the template's hints) and fenced code blocks do not count as
# content. Only top-level items name a step; indented lines are their details.
#
# shortcut: checks the form only (a step is named), not whether the reason holds;
# /code-review and the reviewer judge that, revisit if items pass with no reason (#57).
set -euo pipefail

body="$(cat | tr -d '\r' | perl -0pe 's/<!--.*?-->//gs; s/^[ \t]*```.*?^[ \t]*```[^\n]*$//gms')"

# Prints the lines under "## <title>" up to the next "## " heading.
section() {
  awk -v title="## $1" '
    { line = $0; sub(/[ \t]+$/, "", line) }
    tolower(line) == tolower(title) { inside = 1; found = 1; next }
    inside && /^## / { inside = 0 }
    inside { print }
    END { if (!found) exit 3 }
  ' <<<"$body"
}

errors=0
fail() {
  echo "PR description: $1" >&2
  errors=$((errors + 1))
}

if smallest="$(section "Smallest change")"; then
  items="$(grep -E '^[-*] ' <<<"$smallest" || true)"
  if [[ -z "$items" ]]; then
    fail '"Smallest change" has no items. List each thing the PR adds with the ladder step it stopped at, or "- Nothing added: <why>".'
  else
    while IFS= read -r item; do
      if ! grep -qiE 'step [1-5]\b|^[-*] nothing added: *[^ ]' <<<"$item"; then
        fail "this \"Smallest change\" item names no ladder step (step 1-5): $item"
      fi
    done <<<"$items"
    if grep -qiE '^[-*] nothing added' <<<"$items" && [[ "$(wc -l <<<"$items")" -gt 1 ]]; then
      fail '"Nothing added" cannot sit next to other "Smallest change" items.'
    fi
  fi
else
  fail 'missing the "## Smallest change" section (see .github/pull_request_template.md).'
fi

if left_out="$(section "Left out or not verified")"; then
  if ! grep -qE '[^[:space:]]' <<<"$left_out"; then
    fail '"Left out or not verified" is empty. Say what was skipped or not checked, or "Nothing."'
  fi
else
  fail 'missing the "## Left out or not verified" section.'
fi

if [[ "$errors" -gt 0 ]]; then
  exit 1
fi
echo "PR description: smallest-change sections are filled in"
