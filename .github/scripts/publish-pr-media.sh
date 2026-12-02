#!/usr/bin/env bash
# Copies e2e screenshots and GIFs to the pr-media branch under pr-<n>/<sha>/
# and keeps one comment on the PR that shows them. Needs GH_TOKEN, PR_NUMBER,
# HEAD_SHA, RUN_URL, JOB_STATUS and GITHUB_REPOSITORY.
set -euo pipefail

src="$(pwd)/server/e2e/artifacts"
short="${HEAD_SHA:0:7}"
dest="pr-$PR_NUMBER/$short"
work="$(mktemp -d)"
marker="<!-- e2e-media -->"

shopt -s nullglob
shots=("$src"/shots/*.png)
gifs=("$src"/gifs/*.gif)

git config --global user.name "github-actions[bot]"
git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"

remote="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
if git ls-remote --exit-code --heads "$remote" pr-media >/dev/null 2>&1; then
  git clone --quiet --depth 1 --branch pr-media "$remote" "$work"
else
  git init --quiet "$work"
  git -C "$work" checkout --quiet --orphan pr-media
  printf '# pr-media\n\nScreenshots and GIFs from e2e runs, shown in PR comments. Safe to prune.\n' >"$work/README.md"
fi

mkdir -p "$work/$dest"
for f in "${shots[@]}" "${gifs[@]}"; do cp "$f" "$work/$dest/"; done
git -C "$work" add -A
if ! git -C "$work" diff --cached --quiet; then
  git -C "$work" commit --quiet -m "media for #$PR_NUMBER at $short"
  git -C "$work" push --quiet "$remote" pr-media
fi

raw="https://raw.githubusercontent.com/${GITHUB_REPOSITORY}/pr-media/$dest"
status_line="✅ journeys passed"
[[ "$JOB_STATUS" == "success" ]] || status_line="❌ journeys failed: see the run for traces"

{
  echo "$marker"
  echo "## Visual validation (e2e) — \`$short\`"
  echo
  echo "$status_line · [run, videos and traces]($RUN_URL)"
  echo
  if ((${#shots[@]})); then
    echo "### Screenshots"
    for f in "${shots[@]}"; do
      name="$(basename "$f")"
      echo "<details><summary>${name%.png}</summary>"
      echo
      echo "![${name%.png}]($raw/$name)"
      echo "</details>"
    done
    echo
  fi
  if ((${#gifs[@]})); then
    echo "### GIFs"
    for f in "${gifs[@]}"; do
      name="$(basename "$f")"
      echo "<details><summary>${name%.gif}</summary>"
      echo
      echo "![${name%.gif}]($raw/$name)"
      echo "</details>"
    done
  fi
} >"$work/comment.md"

existing="$(gh api "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" --paginate \
  --jq ".[] | select(.body | startswith(\"$marker\")) | .id" | head -n 1)"
if [[ -n "$existing" ]]; then
  gh api -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$existing" -F body=@"$work/comment.md" >/dev/null
else
  gh api "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -F body=@"$work/comment.md" >/dev/null
fi
