#!/usr/bin/env bash
# Reads changed file paths (one per line) on stdin and prints which CI areas
# must run, as key=value lines for $GITHUB_OUTPUT:
#   hub=true|false  server=true|false  browser=true|false
# Docs-only changes (*.md, docs/, LICENSE) run none of them; the hygiene job
# always runs on its own. Workflow and script changes run the jobs they feed.
set -euo pipefail

hub=false
server=false
browser=false

# The second test keeps a last line that has no trailing newline.
while IFS= read -r path || [[ -n "$path" ]]; do
  [[ -z "$path" ]] && continue
  case "$path" in
    *.md | docs/* | LICENSE) continue ;;
  esac
  case "$path" in
    contracts/*)
      hub=true
      server=true
      ;;
    hub/*) hub=true ;;
    server/e2e/*) browser=true ;;
    server/*)
      server=true
      browser=true
      ;;
    .github/workflows/ci.yml | scripts/replay-e2e.sh)
      hub=true
      server=true
      ;;
    # The server's Fly config: the image job checks it, and main deploys it.
    infra/fly/server.toml) server=true ;;
    .github/workflows/e2e.yml | .github/scripts/publish-pr-media.sh) browser=true ;;
    .github/scripts/changed-areas.sh)
      hub=true
      server=true
      browser=true
      ;;
  esac
done

echo "hub=$hub"
echo "server=$server"
echo "browser=$browser"
