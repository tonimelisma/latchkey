# Worktrees in a local session

Only for a local session on a Mac: a cloud session's clone is its own (CLAUDE.md, "Two ways to
work").

- A local session works in a worktree of its own (`EnterWorktree`), never in the main checkout,
  which stays on `main`. `scripts/link-local-files.sh` (run by the Mac app's Makefile) links the
  gitignored local files (`.env`, macos/Config/Local.xcconfig) into the worktree, so a
  worktree build is signed like the main checkout's and macOS treats it as the same app.
- `script/stage post-merge` and `script/stage start` clear away what finished work left on this computer
  (`scripts/local-cleanup.sh`): worktrees and local branches whose work is on main or in a merged pull
  request, and a main checkout left on such a branch or behind. They name everything they keep, with
  why: uncommitted, not merged, or in use. `git branch -d` can't do this: a squash merge puts another
  commit on main, so git takes the branch for unmerged.
- What the script keeps is for the session that made it to finish or remove: the session's own worktree,
  which it leaves with `ExitWorktree` (`remove`) as soon as its task is merged, and a helper agent's,
  removed right after its branch is merged. A helper is never resumed after that; start a new one.
- `ExitWorktree` (`remove`) refuses whenever the session made commits, even when they are
  already on GitHub's main (it counts from where the branch started), and a squash merge puts
  other commits on main. So before leaving: check that nothing is uncommitted and that the work
  is safe on GitHub: the branch's pull request is merged and its head is this HEAD
  (`gh api repos/tonimelisma/latchkey/pulls/<n> --jq '.merged, .head.sha'`). Then call it with
  `discard_changes: true`. That check is the only thing that makes the override safe; without
  it, never use it.
