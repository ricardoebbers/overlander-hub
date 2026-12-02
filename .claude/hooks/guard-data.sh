#!/usr/bin/env bash
# PreToolUse guard: the agent must never create or change files under any data/
# directory in the repo. That is where real trip data lives at runtime (DV-01, DV-05).
set -euo pipefail

root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}"
target="$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')"
[[ -z "$target" ]] && exit 0

case "$target" in
  /*) relative="${target#"$root"/}" ;;
  *)  relative="$target" ;;
esac
# Outside the repo: not ours to judge.
[[ "$relative" == /* ]] && exit 0

if [[ "/$relative" == */data/* ]]; then
  jq -n --arg why "Writes under data/ are blocked: that directory holds real trip data, which never goes through the agent or the repo (DV-01). Use samples/ or a test tmp dir instead." \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $why}}'
fi
exit 0
