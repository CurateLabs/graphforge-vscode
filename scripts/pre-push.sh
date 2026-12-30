#!/usr/bin/env bash
# The quality gate. Tests run here, before the push; CI runs only the quick
# static checks.
#
#   scripts/pre-push.sh [--all] [commit]    (default commit: HEAD)
#
# A tree that passed is recorded, so pushing it again runs nothing; --all runs
# it anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

all=false
if [[ "${1:-}" == --all ]]; then
  all=true
  shift
fi
commit="$(git rev-parse --verify "${1:-HEAD}^{commit}")"
tree="$(git rev-parse "$commit^{tree}")"
passed="$(git rev-parse --path-format=absolute --git-common-dir)/pre-push-passed"

if [[ "$all" == false ]] && grep -qsx "$tree" "$passed"; then
  echo "pre-push: this tree already passed."
  exit 0
fi

# The gate tests the files on disk, so those must be the files being pushed.
if [[ "$tree" != "$(git rev-parse 'HEAD^{tree}')" ]]; then
  echo "pre-push: check out $commit first; it is not the current HEAD and has not passed." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
  echo "pre-push: commit or stash local changes first, so the tested tree is the pushed tree." >&2
  git status --short >&2
  exit 1
fi

# Documentation that no test reads and no package ships needs no build.
base=""
if [[ "$all" == false ]] && ! base="$(git merge-base origin/main "$commit" 2>/dev/null)"; then
  echo "pre-push: no comparison base; running the full gate."
  all=true
fi
if [[ "$all" == false ]] && ! git diff --name-only --no-renames "$base" "$commit" |
  grep -Evq '^(docs/.*\.md|\.github/.*|azure-pipelines\.yml)$'; then
  echo "pre-push: only documentation and workflows changed; no tests to run."
  exit 0
fi

desktop=()
if [[ "$(uname)" == Linux ]]; then
  command -v xvfb-run >/dev/null || {
    echo "pre-push: install xvfb; see docs/engineering/TESTING.md" >&2
    exit 1
  }
  desktop=(xvfb-run -a)
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/graphforge-vscode-pre-push.XXXXXX")"
trap 'rm -rf "$work"' EXIT

git submodule update --init --recursive
npm run check
npm run compile
npm run verify:package
node --test scripts/qualify-hub-clone.test.cjs scripts/xyg-coverage.test.mjs \
  scripts/qualify-xyg.test.mjs scripts/verify-release-vsix.test.mjs
PYTHONDONTWRITEBYTECODE=1 python3 src/test/fixtures/pythonHostGeneration.test.py
npm run qualify:xyg -- "$PWD/dist/core/node_modules/@curatelabs/graphforge" "$work/xyg"
npm run test:unit:run
# The tests change user settings. A setting left by an aborted run hangs the next
# one, so each run starts with a new profile.
rm -rf .vscode-test/user-data
# CI=1 selects Chromium's software WebGL, which needs no display hardware.
# The ${a[@]+...} form keeps an empty array valid in macOS's bash 3.2.
CI=1 ${desktop[@]+"${desktop[@]}"} npx --no-install vscode-test
npm run package -- --no-dependencies -o "$work/graphforge.vsix"

# Record a pass only for the same committed files that the gate started with.
if [[ "$tree" != "$(git rev-parse 'HEAD^{tree}')" || -n "$(git status --porcelain)" ]]; then
  echo "pre-push: HEAD or working files changed during checks; run the gate again." >&2
  exit 1
fi
echo "$tree" >>"$passed"
echo "pre-push: passed"
