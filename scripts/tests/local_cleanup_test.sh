#!/bin/sh
# Tests for scripts/local-cleanup.sh in a temporary repository with an "origin" of its own and a
# stand-in for gh. Run: scripts/tests/local_cleanup_test.sh (or `make -C relay script-tests`). Needs jq.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
work=$(cd "$work" && pwd -P) # git prints real paths
trap 'rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n%s\n' "$1" "$(cat "$work/out")"; fails=$((fails + 1)); }
yes() { name=$1; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }
no() { name=$1; shift; if "$@" >/dev/null 2>&1; then bad "$name"; else ok "$name"; fi; }
g() { git -c user.name=t -c user.email=t@example.com "$@"; }
branch() { g -C "$main" show-ref --verify --quiet "refs/heads/$1"; }
said() { grep -qF -- "$1" "$work/out"; }

main=$work/main
trees=$main/.claude/worktrees
g init -q --bare -b main "$work/origin.git"
g init -q -b main "$main"
g -C "$main" remote add origin "$work/origin.git"
printf 'build/\n.claude/worktrees/\n' >"$main/.gitignore"
mkdir -p "$main/scripts" "$work/bin"
cp "$root/scripts/local-cleanup.sh" "$main/scripts/" 2>/dev/null
g -C "$main" add .gitignore scripts
g -C "$main" commit -q -m start
g -C "$main" push -q -u origin main

# gh pr list's part: $work/prs has a line for each pull request: <branch> <head commit> <merged or not>.
: >"$work/prs"
cat >"$work/bin/gh" <<EOS
#!/bin/sh
[ -z "\${NO_GITHUB:-}" ] || exit 1
for a in "\$@"; do case "\$a" in head=o:*) want=\${a#head=o:} ;; esac; done
while read -r b sha merged; do [ "\$b" != "\$want" ] || [ "\$merged" != merged ] || echo "\$sha"; done <"$work/prs"
EOS
chmod +x "$work/bin/gh"

# work <branch>: a worktree on a branch with a commit of its own.
work() {
  g -C "$main" worktree add -q -b "$1" "$trees/$1" main
  echo "$1" >"$trees/$1/$1.txt"
  g -C "$trees/$1" add "$1.txt"
  g -C "$trees/$1" commit -q -m "$1"
}
pr() { echo "$1 $(g -C "$main" rev-parse "$1") $2" >>"$work/prs"; } # <branch> <merged|closed>
clean() { (cd "${1:-$main}" && PATH="$work/bin:$PATH" GH_REPO=o/r "$main/scripts/local-cleanup.sh") >"$work/out" 2>&1; }

work squashed && pr squashed merged
work behind && pr behind merged && g -C "$trees/behind" commit -q --allow-empty -m "after the merge"
work unmerged
work closed && pr closed closed
work edited && pr edited merged && echo more >>"$trees/edited/edited.txt"
work untracked && pr untracked merged && echo new >"$trees/untracked/new.txt"
work busy && pr busy merged
(cd "$trees/busy" && exec sleep 60) &
busy=$!
work locked && pr locked merged && g -C "$main" worktree lock --reason "claude session s (pid $$)" "$trees/locked"
work stale && pr stale merged && g -C "$main" worktree lock --reason "claude session s (pid 99999999)" "$trees/stale"
work mine && pr mine merged
g -C "$main" worktree add -q -b fresh "$trees/fresh" main
g -C "$main" branch old-merged main
g -C "$main" worktree add -q -b loose "$trees/loose" main && g -C "$trees/loose" commit -q --allow-empty -m loose
g -C "$main" worktree remove "$trees/loose" && pr loose merged
g -C "$main" checkout -q -b in-main && g -C "$main" commit -q --allow-empty -m in-main && pr in-main merged
g clone -q "$work/origin.git" "$work/other" && g -C "$work/other" commit -q --allow-empty -m newer && g -C "$work/other" push -q origin main

(export NO_GITHUB=1; clean "$trees/mine")
yes "without GitHub it keeps what git can't prove" branch squashed
yes "and says so" said "couldn't ask GitHub"

yes "it runs from a worktree" clean "$trees/mine"
no "a merged worktree goes" test -e "$trees/squashed"
no "with its branch, though a squash merge put other commits on main" branch squashed
yes "a branch with commits after its merge stays" branch behind
yes "in its worktree" test -e "$trees/behind"
yes "unmerged work stays" test -e "$trees/unmerged"
yes "and is named, with why" said "kept unmerged: not merged"
yes "a pull request closed without a merge isn't on main: it stays" branch closed
yes "uncommitted changes stay" test -e "$trees/edited"
yes "and are named, with why" said "kept edited: uncommitted files"
yes "a file git doesn't know stays" test -e "$trees/untracked/new.txt"
yes "a worktree a program runs in stays" test -e "$trees/busy"
yes "a live session's worktree stays" test -e "$trees/locked"
no "one whose session is gone doesn't" test -e "$trees/stale"
yes "the worktree it runs from stays" test -e "$trees/mine"
yes "and it says how to leave it" said "kept mine: you are in it"
yes "a worktree just made, with no commit yet, stays" test -e "$trees/fresh"
no "a branch already in main goes" branch old-merged
no "a merged branch without a worktree goes" branch loose
yes "the main checkout is back on main" test "$(g -C "$main" branch --show-current)" = main
yes "and up to date" test "$(g -C "$main" rev-parse HEAD)" = "$(g -C "$work/other" rev-parse HEAD)"
no "and its merged branch is gone" branch in-main

g -C "$work/other" commit -q --allow-empty -m newest && g -C "$work/other" push -q origin main
echo stray >"$main/stray.txt"
clean
yes "a file git doesn't know doesn't keep main behind" test "$(g -C "$main" rev-parse HEAD)" = "$(g -C "$work/other" rev-parse HEAD)"
yes "and it stays" test -e "$main/stray.txt"
rm "$main/stray.txt"

touch -t 202001010000 "$main/.git/worktrees/fresh/HEAD"
clean
no "one that stayed empty goes" test -e "$trees/fresh"
no "a merged worktree goes once it is left" test -e "$trees/mine"

g -C "$main" checkout -q -b half-done && echo x >"$main/half.txt" && pr half-done merged
clean
yes "the main checkout isn't moved with files uncommitted" test "$(g -C "$main" branch --show-current)" = half-done
yes "nor is its file touched" test -e "$main/half.txt"
echo y >"$main/scripts/local-cleanup.sh.stash" && g -C "$main" stash push -q -u
clean
yes "stashes are counted, never dropped" said "1 stash"
yes "and still there" test -n "$(g -C "$main" stash list)"

kill "$busy" 2>/dev/null
wait "$busy" 2>/dev/null
[ "$fails" = 0 ] || exit 1
