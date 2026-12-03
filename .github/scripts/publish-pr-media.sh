#!/usr/bin/env bash
# Publishes e2e evidence to the pr-media branch.
#   push to main → main/: the screenshots become the "before" baseline.
#   pull request → pr-<n>/<sha>/: screenshots and flipbooks, plus one PR
#                  comment with a main | this PR table and the flipbooks.
# Needs GH_TOKEN, GITHUB_REPOSITORY, HEAD_SHA, RUN_URL, JOB_STATUS, and
# PR_NUMBER for pull requests.
set -euo pipefail

src="$(pwd)/server/e2e/artifacts"
short="${HEAD_SHA:0:7}"
work="$(mktemp -d)"
marker="<!-- e2e-media -->"
remote="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
raw_base="https://raw.githubusercontent.com/${GITHUB_REPOSITORY}/pr-media"

shopt -s nullglob
shots=("$src"/shots/*.png)
flips=("$src"/flipbooks/*.png)

git config --global user.name "github-actions[bot]"
git config --global user.email "41898282+github-actions[bot]@users.noreply.github.com"

if [[ -z "${PR_NUMBER:-}" ]]; then dest="main"; else dest="pr-$PR_NUMBER/$short"; fi

# The branch holds every PR's images (thousands of files): fetch only trees,
# and check out only the folder this run writes.
if git ls-remote --exit-code --heads "$remote" pr-media >/dev/null 2>&1; then
  git clone --quiet --depth 1 --filter=blob:none --no-checkout --branch pr-media "$remote" "$work"
  git -C "$work" sparse-checkout set --no-cone "/$dest/"
  git -C "$work" checkout --quiet pr-media
else
  git init --quiet "$work"
  git -C "$work" checkout --quiet --orphan pr-media
  printf '# pr-media\n\nScreenshots and flipbooks from e2e runs, shown in PR comments. main/ is the baseline from the latest main build. Safe to prune.\n' >"$work/README.md"
fi

# Baseline names, read from the tree since main/ is not checked out on PR runs.
declare -A baseline=()
if git -C "$work" rev-parse --verify --quiet HEAD >/dev/null; then
  while IFS= read -r path; do baseline["${path#main/}"]=1; done < <(git -C "$work" ls-tree --name-only HEAD main/)
fi

if [[ -z "${PR_NUMBER:-}" ]]; then
  rm -rf "${work:?}/$dest"
  mkdir -p "$work/$dest"
  for f in "${shots[@]}"; do cp "$f" "$work/$dest/"; done
else
  mkdir -p "$work/$dest/flipbooks"
  for f in "${shots[@]}"; do cp "$f" "$work/$dest/"; done
  for f in "${flips[@]}"; do cp "$f" "$work/$dest/flipbooks/"; done
fi

git -C "$work" add -A
if ! git -C "$work" diff --cached --quiet; then
  git -C "$work" commit --quiet -m "e2e media: $dest"
  # Runs for main and for PRs can publish at the same time.
  for attempt in 1 2 3; do
    git -C "$work" push --quiet "$remote" HEAD:pr-media && break
    [[ $attempt == 3 ]] && exit 1
    # The clone is shallow; deepen it so the rebase can find a merge base.
    # Through origin, so the fetch keeps the clone's no-blobs filter.
    git -C "$work" fetch --quiet --deepen=50 origin pr-media
    git -C "$work" rebase --quiet FETCH_HEAD
  done
fi

[[ -z "${PR_NUMBER:-}" ]] && exit 0

status_line="✅ journeys passed"
[[ "$JOB_STATUS" == "success" ]] || status_line="❌ journeys failed: see the run for traces"

{
  echo "$marker"
  echo "## Visual validation (e2e) — \`$short\`"
  echo
  echo "$status_line · [run, full videos and traces]($RUN_URL)"
  echo
  if ((${#flips[@]})); then
    echo "### Flipbooks (one frame per step)"
    for f in "${flips[@]}"; do
      name="$(basename "$f" .png)"
      echo "<details><summary>$name</summary>"
      echo
      echo "![$name]($raw_base/$dest/flipbooks/$name.png)"
      echo "</details>"
    done
    echo
  fi
  if ((${#shots[@]})); then
    echo "### Before × after"
    echo
    echo "\"main\" is the latest build of \`main\`; a screen missing there is new in this PR."
    echo
    for f in "${shots[@]}"; do
      name="$(basename "$f" .png)"
      if [[ -n "${baseline[$name.png]:-}" ]]; then
        before="![main]($raw_base/main/$name.png)"
      else
        before="_new screen_"
      fi
      echo "<details><summary>$name</summary>"
      echo
      echo "| main | this PR |"
      echo "| --- | --- |"
      echo "| $before | ![this PR]($raw_base/$dest/$name.png) |"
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
