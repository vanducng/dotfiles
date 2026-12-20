#!/usr/bin/env bash
# git-sync-repos against a throwaway HOME with a local origin: a clone on a feature branch or a detached HEAD keeps
# its branch and its uncommitted work; a clone on main is fast-forwarded and its uncommitted work restored.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "OK: $*"; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
cp "$ROOT/dotfiles/bin/.local/bin/git-sync-repos" "$T/bin/"
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --file "$T/gitconfig" user.name test
git config --file "$T/gitconfig" user.email test@example.test
git config --file "$T/gitconfig" init.defaultBranch main

git init -q --bare "$T/origin.git"
git clone -q "$T/origin.git" "$T/seed" 2>/dev/null
echo one >"$T/seed/a.txt"; git -C "$T/seed" add a.txt; git -C "$T/seed" commit -qm one; git -C "$T/seed" push -q origin main
git clone -q "$T/origin.git" "$T/home/skills"
echo two >"$T/seed/a.txt"; git -C "$T/seed" commit -qam two; git -C "$T/seed" push -q origin main

run() { HOME="$T/home" bash "$T/bin/git-sync-repos"; }
S="$T/home/skills"

git -C "$S" switch -q -c feat/x
echo wip >"$S/b.txt"; echo edit >>"$S/a.txt"
run
[[ "$(git -C "$S" branch --show-current)" == feat/x ]] || fail "a feature branch was switched to $(git -C "$S" branch --show-current)"
[[ -f "$S/b.txt" && "$(tail -1 "$S/a.txt")" == edit ]] || fail "uncommitted work on a feature branch was moved"
[[ -z "$(git -C "$S" stash list)" ]] || fail "a feature branch's work was stashed"
[[ "$(git -C "$S" rev-parse origin/main)" == "$(git -C "$T/seed" rev-parse HEAD)" ]] || fail "a feature branch's clone was not fetched"
grep -q 'skip skills: on feat/x, not main; fetched only' "$T/home/.local/log/git-sync-repos.log" || fail "the skip is not logged"
pass "a feature branch keeps its branch and work, and is fetched"

git -C "$S" stash -q -u; git -C "$S" switch -q --detach main; git -C "$S" stash pop -q
run
[[ -z "$(git -C "$S" branch --show-current)" ]] || fail "a detached HEAD was switched to a branch"
[[ -f "$S/b.txt" ]] || fail "uncommitted work on a detached HEAD was moved"
pass "a detached HEAD is left alone"

git -C "$S" stash -q -u; git -C "$S" switch -q main; git -C "$S" stash pop -q; git -C "$S" checkout -q -- a.txt
run
[[ "$(git -C "$S" branch --show-current)" == main ]] || fail "main is no longer checked out"
[[ "$(git -C "$S" rev-parse HEAD)" == "$(git -C "$T/seed" rev-parse HEAD)" ]] || fail "main was not fast-forwarded"
[[ -f "$S/b.txt" ]] || fail "uncommitted work on main was not restored"
[[ -z "$(git -C "$S" stash list)" ]] || fail "a stash was left behind on main"
pass "main is fast-forwarded and its work restored"
