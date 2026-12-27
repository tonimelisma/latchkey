#!/bin/sh
# Removes what finished work left on this computer: worktrees under .claude/worktrees, local branches,
# and a main checkout left on a merged branch or behind. Run by `script/stage start` and `post-merge`;
# safe to run by hand any time.
#
# Work is finished when it is in origin/main, or when its last commit is part of a merged pull request:
# a squash merge puts another commit on main, so git alone (`git branch -d`) takes it for unmerged. Its
# commits stay on GitHub, under the pull request. Everything else is kept and named, with why: anything
# uncommitted, unmerged or in use, and the worktree this runs from. Stashes are only counted.
#
# Needs git, lsof and gh (logged in), and GH_REPO (owner/name). Without GitHub's answer it keeps what git
# can't prove. Tested by scripts/tests/local_cleanup_test.sh.
set -u

kept() { printf '  kept %s: %s\n' "$1" "$2"; }

# finished <commit> <branch, or nothing>
finished() {
  git merge-base --is-ancestor "$1" "$base" 2>/dev/null && return 0
  [ -n "$2" ] || return 1
  heads=$(gh api -X GET "repos/$repo/pulls" -f state=closed -f per_page=100 -f head="${repo%%/*}:$2" \
    --jq '.[] | select(.merged_at) | .head.sha' 2>/dev/null) || {
    asked=no
    return 1
  }
  for head in $heads; do
    [ "$1" = "$head" ] || git merge-base --is-ancestor "$1" "$head" 2>/dev/null && return 0
  done
  return 1
}

# used <folder>: a program of this user runs in it. Can't tell: it counts as used.
used() {
  command -v lsof >/dev/null 2>&1 || return 0
  lsof -a -u "$(id -u)" -d cwd -Fn 2>/dev/null | DIR=$1 awk '
    BEGIN { p = ENVIRON["DIR"] }
    substr($0, 1, 1) == "n" { d = substr($0, 2); if (d == p || index(d, p "/") == 1) found = 1 }
    END { exit !found }'
}

# lock_holds <reason>: the session that locked the worktree still runs. Claude Code names its pid; a lock
# without one is a person's.
lock_holds() {
  pid=$(printf '%s' "$1" | sed -n 's/.*pid \([0-9][0-9]*\).*/\1/p')
  [ -z "$pid" ] || ps -p "$pid" >/dev/null 2>&1
}

worktree() { # <folder> <lock reason, or nothing>
  name=${1##*/}
  if [ "$1" = "$here" ]; then
    kept "$name" "you are in it; leave it with ExitWorktree, or the next session's start removes it"
    return
  fi
  commit=$(git -C "$1" rev-parse HEAD 2>/dev/null) || return
  branch=$(git -C "$1" branch --show-current)
  if [ -n "$(git -C "$1" status --porcelain 2>/dev/null)" ]; then kept "$name" "uncommitted files"; return; fi
  if ! finished "$commit" "$branch"; then kept "$name" "not merged"; return; fi
  if [ -n "$2" ] && lock_holds "$2"; then kept "$name" "locked by a session that is running"; return; fi
  if used "$1"; then kept "$name" "a program is running in it"; return; fi
  # Just made from main, it counts as merged, but its work may not have begun.
  if [ -n "$(find "$(git -C "$1" rev-parse --absolute-git-dir)/HEAD" -mmin -720 2>/dev/null)" ] &&
    [ -z "$(git -C "$1" reflog show --format=%gs HEAD 2>/dev/null | grep '^commit')" ]; then
    kept "$name" "new, nothing committed yet"
    return
  fi
  [ -z "$2" ] || git worktree unlock "$1"
  # Without --force: git refuses once more if a file isn't committed.
  git worktree remove "$1" && echo "  removed worktree $name"
}

main_checkout() {
  on=$(git -C "$main" branch --show-current)
  # On main, a file git doesn't know is no obstacle: git itself refuses an update that would overwrite one.
  untracked=normal
  [ "$on" != main ] || untracked=no
  if [ -n "$(git -C "$main" status --porcelain --untracked-files=$untracked 2>/dev/null)" ]; then
    kept "the main checkout" "uncommitted files"
    return
  fi
  if [ "$on" != main ]; then
    if ! finished "$(git -C "$main" rev-parse HEAD)" "$on"; then kept "the main checkout on ${on:-a commit}" "not merged"; return; fi
    git -C "$main" checkout -q main || return
    echo "  the main checkout is on main again (it was on ${on:-a commit})"
  fi
  [ "$(git -C "$main" rev-parse HEAD)" = "$(git rev-parse "$base")" ] && return
  if git -C "$main" merge -q --ff-only "$base" >/dev/null 2>&1; then
    echo "  the main checkout is up to date"
  else
    kept "the main checkout" "git can't fast-forward it: commits GitHub's main doesn't have, or a file in the way"
  fi
}

# In one function, which sh reads whole before it runs: the main checkout's update may replace this file.
run() {
  repo=${GH_REPO:?set GH_REPO to owner/name}
  base=refs/remotes/origin/main
  asked=yes
  here=$(git rev-parse --show-toplevel) || exit 1
  main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
  git fetch -q --prune origin || { echo "  couldn't reach GitHub; nothing removed"; exit 1; }
  git worktree prune
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT

  git worktree list --porcelain | awk '
    /^worktree / { if (wt != "") print wt "\t" lock; wt = substr($0, 10); lock = "" }
    /^locked/ { lock = $0 }
    END { if (wt != "") print wt "\t" lock }' >"$list"
  while IFS="$(printf '\t')" read -r folder lock; do
    case "$folder" in "$main"/.claude/worktrees/*) worktree "$folder" "$lock" </dev/null ;; esac
  done <"$list"

  main_checkout

  # Those in a worktree still there were spoken of above.
  git for-each-ref --format='%(refname:short)%09%(objectname)%09%(worktreepath)' refs/heads >"$list"
  while IFS="$(printf '\t')" read -r branch commit folder; do
    { [ "$branch" = main ] || [ -n "$folder" ]; } && continue
    if finished "$commit" "$branch" </dev/null; then
      # Only while it is still that commit.
      git update-ref -d "refs/heads/$branch" "$commit" && echo "  deleted local branch $branch"
    else
      kept "$branch" "not merged"
    fi
  done <"$list"

  [ "$asked" = yes ] || echo "  couldn't ask GitHub about every pull request, so some merged work may be kept"
  stashes=$(git stash list | wc -l | tr -d ' ')
  [ "$stashes" = 0 ] || echo "  $stashes stash(es) here: look at them with git stash list"
  exit 0
}
run
