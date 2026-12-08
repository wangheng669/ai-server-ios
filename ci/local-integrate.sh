#!/bin/bash
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# == 1 && "$1" =~ ^[0-9a-f]{40}$ ]] || die 'Usage: bash ci/local-integrate.sh FULL_LOCAL_COMMIT_SHA'
candidate="$1"
cd "$(git rev-parse --show-toplevel)"
root="$PWD"
[[ "$(uname -s):$(uname -m)" == Darwin:x86_64 ]] || die 'Run this on the Intel macOS build machine.'
[[ "$(git symbolic-ref --quiet --short HEAD)" == local-main ]] || die 'Run from the local-main worktree.'

common="$(git rev-parse --path-format=absolute --git-common-dir)"
lock="$common/ios-local-integrate.lock"
mkdir "$lock" || die 'Local integration is already running.'
tmp=''
checkout=''
cleanup() {
  if [[ -n "$checkout" ]] && ! git -C "$root" worktree remove "$checkout"; then
    printf 'Preserved integration files at %s\n' "$tmp" >&2
  elif [[ -n "$tmp" ]]; then
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$tmp" ||
      printf 'Preserved integration files at %s\n' "$tmp" >&2
  fi
  rmdir "$lock"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

[[ -z "$(git status --porcelain)" ]] || die 'Local integration worktree is not clean.'
base="$(git rev-parse HEAD)"
git cat-file -e "$candidate^{commit}" || die 'Commit is not present locally.'
if git merge-base --is-ancestor "$candidate" "$base"; then
  printf 'Already integrated: %s\n' "$candidate"
  exit 0
fi

tree="$(git merge-tree --write-tree "$base" "$candidate")" || die 'Merge conflict. Local integration stopped.'
[[ "$tree" =~ ^[0-9a-f]{40}$ ]] || die 'Unable to identify the merge tree.'
merged="$(printf 'Merge %s into local-main\n\nLocal-CI-Base: %s\nLocal-CI-Head: %s\nLocal-CI-Tree: %s\n' \
  "${candidate:0:12}" "$base" "$candidate" "$tree" | git commit-tree "$tree" -p "$base" -p "$candidate")"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/focus-local-ci.XXXXXX")"
checkout="$tmp/worktree"
git -c core.hooksPath=/dev/null worktree add --detach "$checkout" "$merged"
log_dir="$root/.artifacts/local-integration"
mkdir -p "$log_dir"
(
  cd "$checkout"
  git diff --check "$base" "$merged"
  ruby ci/check-no-tests.rb
  xcodebuild build -quiet -project AIServerClient.xcodeproj -scheme AIServerClient \
    -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath "$tmp/DerivedData" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO
) 2>&1 | tee "$log_dir/$merged.log"

[[ "$(git symbolic-ref --quiet --short HEAD)" == local-main && "$(git rev-parse HEAD)" == "$base" && -z "$(git status --porcelain)" ]] \
  || die 'Local integration base changed during the build.'
git -c core.hooksPath=/dev/null merge --ff-only "$merged"
printf 'Local integration passed: %s; tree: %s\n' "$merged" "$tree"
