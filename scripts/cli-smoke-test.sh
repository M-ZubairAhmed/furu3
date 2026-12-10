#!/bin/bash
# End-to-end smoke test of the furu3 binary against a throwaway repo.
# Usage: scripts/cli-smoke-test.sh <path-to-furu3>
set -euo pipefail

FURU3="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/furu3-cli.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export HOME="$WORK/home"; mkdir -p "$HOME"

pass=0
ok()   { echo "  ok   $*"; pass=$((pass+1)); }
fail() { echo "  FAIL $*" >&2; exit 1; }
expect_exit() { # <code> <description> -- cmd...
    local want="$1" desc="$2"; shift 3
    set +e; out=$("$@" 2>&1); got=$?; set -e
    [[ "$got" == "$want" ]] || { echo "$out" >&2; fail "$desc (exit $got, want $want)"; }
    ok "$desc"
}

cd "$WORK"
git init -q --bare -b main origin.git
git clone -q origin.git repo 2>/dev/null
git -C repo switch -q -c main
echo hi > repo/README; git -C repo add README; git -C repo commit -qm init; git -C repo push -q -u origin main

echo "furu3 CLI smoke test ($FURU3)"

expect_exit 0 "--help" -- "$FURU3" --help
expect_exit 64 "remove with no targets is a usage error" -- "$FURU3" -C repo remove

expect_exit 0 "create new branch" -- "$FURU3" -C repo create feat/a --terminal none
[[ -d "$WORK/repo-feat-a" ]] || fail "worktree dir created"
grep -q "Workspace ready!" <<<"$out" || fail "create prints summary"
grep -q "claude --name feat/a" <<<"$out" || fail "create prints fallback command"
ok "create output"

expect_exit 0 "create again reuses" -- "$FURU3" -C repo create feat/a --terminal none
grep -q "existing worktree" <<<"$out" || fail "reuse message"

pushd repo >/dev/null
expect_exit 0 "list from cwd (no -C)" -- "$FURU3" list
popd >/dev/null
grep -q "feat/a" <<<"$out" && grep -q "../repo-feat-a" <<<"$out" || fail "list shows worktree"

expect_exit 0 "ls --json" -- "$FURU3" -C repo ls --json
python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(w.get("branch")=="feat/a" and w.get("base")=="main" for w in d), d' <<<"$out" \
    || fail "json has feat/a with base main"
ok "json parses"

echo dirty > repo-feat-a/dirty.txt
expect_exit 0 "create second worktree" -- "$FURU3" -C repo create b --terminal none
expect_exit 1 "remove refuses dirty worktree" -- "$FURU3" -C repo remove feat/a b
grep -q "nothing was removed" <<<"$out" || fail "blocked message"
[[ -d repo-feat-a && -d repo-b ]] || fail "nothing removed when blocked"
ok "atomic refusal"

expect_exit 0 "rm -f removes both" -- "$FURU3" -C repo rm -f feat/a b
[[ ! -d repo-feat-a && ! -d repo-b ]] || fail "dirs removed"
git -C repo show-ref --verify --quiet refs/heads/feat/a && fail "branch deleted"
ok "branches deleted"

expect_exit 0 "create orphan" -- "$FURU3" -C repo create orphan --terminal none
rm -rf repo-orphan
expect_exit 0 "prune --dry-run" -- "$FURU3" -C repo prune --dry-run
grep -q "Would delete" <<<"$out" || fail "dry run wording"
git -C repo show-ref --verify --quiet refs/heads/orphan || fail "dry run keeps branch"
expect_exit 0 "prune" -- "$FURU3" -C repo prune
git -C repo show-ref --verify --quiet refs/heads/orphan && fail "prune deletes orphan branch"
ok "prune deleted orphan"

expect_exit 1 "create main (checked out in repo) fails" -- "$FURU3" -C repo create main --terminal none
grep -q "^Error: " <<<"$out" || fail "errors are prefixed"

expect_exit 1 "not a repo" -- "$FURU3" -C "$WORK/home" list

echo "All $pass checks passed."
