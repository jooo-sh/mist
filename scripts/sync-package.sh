#!/bin/sh
# Mirrors one folder of this repo to its own repository, keeping that folder's commit history,
# so a package (like plugins/mist-push) can live here and still be installed from its own repo.
#
#   scripts/sync-package.sh plugins/mist-push git@github.com:<owner>/mist-push.git
#   scripts/sync-package.sh plugins/mist-push          # no remote: writes branch split/mist-push here
#
# Only committed history is mirrored. The split is deterministic, so each run fast-forwards the
# target repo as long as this repo's history isn't rewritten. Pass a branch name as the third
# argument to push somewhere other than main.
set -eu

prefix=${1:?usage: sync-package.sh <folder> [remote-url] [branch]}
prefix=${prefix%/}
remote=${2:-}
branch=${3:-main}
root=$(git rev-parse --show-toplevel)
name=$(basename "$prefix")

if ! git -C "$root" cat-file -e "HEAD:$prefix" 2>/dev/null; then
  echo "error: $prefix isn't in the committed tree (commit it first)" >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

git clone --quiet --no-local --single-branch --branch "$(git -C "$root" rev-parse --abbrev-ref HEAD)" "$root" "$tmp/repo"
cd "$tmp/repo"
FILTER_BRANCH_SQUELCH_WARNING=1 git filter-branch --prune-empty --subdirectory-filter "$prefix" HEAD >/dev/null

if [ -z "$remote" ]; then
  git -C "$root" fetch --quiet "$tmp/repo" "+HEAD:refs/heads/split/$name"
  echo "Wrote split/$name ($(git rev-parse --short HEAD), $(git rev-list --count HEAD) commits)"
else
  git push "$remote" "HEAD:refs/heads/$branch"
fi
