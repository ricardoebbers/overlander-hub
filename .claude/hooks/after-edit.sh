#!/usr/bin/env bash
# PostToolUse: after the agent edits a file in the repo,
#   1. refuse real-trip words (scripts/check-trip-words.sh, list kept outside the repo);
#   2. run `mix format` on Elixir files under hub/ or server/.
# Exit code 2 sends the message on stderr back to the agent.
set -uo pipefail

root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}"
target="$(jq -r '.tool_input.file_path // .tool_response.filePath // empty')"
[[ -z "$target" || ! -f "$target" ]] && exit 0

relative="${target#"$root"/}"
[[ "$relative" == /* ]] && exit 0

if ! words_out="$("$root/scripts/check-trip-words.sh" "$target" 2>&1)"; then
  printf '%s\nRemove the real-trip words from %s (see CLAUDE.md, "No real trip data").\n' "$words_out" "$relative" >&2
  exit 2
fi

case "$relative" in
  hub/*.ex|hub/*.exs|hub/*.heex) app=hub ;;
  server/*.ex|server/*.exs|server/*.heex) app=server ;;
  *) exit 0 ;;
esac

export LANG="${LANG:-C.UTF-8}" LC_ALL="${LC_ALL:-C.UTF-8}"
if ! fmt_out="$(cd "$root/$app" && mix format "${relative#"$app"/}" 2>&1)"; then
  printf 'mix format failed on %s:\n%s\n' "$relative" "$fmt_out" >&2
  exit 2
fi
exit 0
