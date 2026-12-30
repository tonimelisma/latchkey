#!/bin/sh
# Tests for script/stage pre-merge and post-merge, with stand-ins for gh and the commands it runs.
# Run: scripts/tests/stage_test.sh (or `make -C relay script-tests`). Needs jq.
# Validates: FR-1601
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
called() { if grep -qF -- "$2" "$work/calls"; then ok "$1"; else bad "$1: $(cat "$work/calls")"; fi; }
never() { if grep -qF -- "$2" "$work/calls"; then bad "$1"; else ok "$1"; fi; }

mkdir -p "$work/bin" "$work/repo/script" "$work/repo/scripts"
cp "$root/script/stage" "$work/repo/script/"
cat >"$work/bin/gh" <<EOS
#!/bin/sh
shift
echo "gh \$*" >>"$work/calls"
path= jq=.
while [ \$# -gt 0 ]; do
  case "\$1" in
    -H | -X | -f) shift 2 ;;
    --jq) jq=\$2; shift 2 ;;
    --paginate) shift ;;
    *) path=\$1; shift ;;
  esac
done
case "\$path" in
  repos/o/r) echo '{"default_branch":"main"}' ;;
  repos/o/r/pulls/7) echo '{"merged":false,"merge_commit_sha":"m111","head":{"sha":"h111"},"title":"feat: t","body":"b","user":{"login":"u"}}' ;;
  repos/o/r/pulls/7/merge) echo '{"message":"merged"}' ;;
  repos/o/r/statuses/*) echo '{"state":"success"}' ;;
  repos/o/r/releases*) echo '[]' ;;
  repos/o/r/issues*) echo '[]' ;;
  repos/o/r/pulls\?*) echo '[]' ;;
  repos/o/r/branches*) echo '[{"name":"main"}]' ;;
  *) echo "gh stand-in: unexpected \$path" >&2; exit 1 ;;
esac | jq -r "\$jq"
EOS
mkdir "$work/clone"
printf '#!/bin/sh\ncase "$*" in *--git-common-dir) echo "%s/clone" ;; esac\n' "$work" >"$work/bin/git"
for s in script/ci script/pr-check script/release scripts/branch-cleanup.sh scripts/local-cleanup.sh; do
  printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\n[ "${BREAK:-}" != %s ]\n' "$s" "$work" "$s" >"$work/repo/$s"
done
chmod +x "$work/bin/"* "$work/repo/script/"* "$work/repo/scripts/"*
unset CLAUDE_CODE_REMOTE # a cloud session sets it; the cases that need it do too
stage() { : >"$work/calls"; PATH="$work/bin:$PATH" GH_REPO=o/r "$work/repo/script/stage" "$@" >"$work/out" 2>&1; }
status="gh -H Accept: application/vnd.github+json repos/o/r/statuses/h111 -f state=success -f context=CI gate"

stage pre-merge 7 && bad "pre-merge passed though start never ran" || ok "pre-merge fails when start never ran"
grep -qF "script/stage start" "$work/out" && ok "and says what to run" || bad "it doesn't say what to run: $(cat "$work/out")"
never "and GitHub isn't told that it passed" "statuses"
stage start && ok "start passes" || bad "start failed: $(cat "$work/out")"
called "and clears what an earlier session left" "scripts/local-cleanup.sh"
stage pre-merge 7 && ok "a commit that passed may merge" || bad "pre-merge failed: $(cat "$work/out")"
called "its checks are looked up by commit" "script/ci check h111"
called "GitHub is told" "$status"
for s in script/ci script/pr-check; do
  (export BREAK=$s; stage pre-merge 7) && bad "pre-merge passed though $s failed" || ok "pre-merge fails when $s does"
  never "and GitHub isn't told that it passed" "statuses"
done
stage post-merge 7 && ok "post-merge passes" || bad "post-merge failed: $(cat "$work/out")"
called "it merges the commit it saw" "-f sha=h111"
called "releases the merge's commit" "script/release m111"
called "and clears away finished branches" "scripts/branch-cleanup.sh"
called "and what finished work left on this computer" "scripts/local-cleanup.sh"
(export BREAK=scripts/local-cleanup.sh; stage post-merge 7) && ok "leftovers don't fail a merge" || bad "leftovers failed post-merge"
(export BREAK=script/release; stage post-merge 7) && bad "a failed release was ignored" || ok "a failed release fails post-merge"
(export CLAUDE_CODE_REMOTE=true; stage post-merge 7) && ok "a cloud session merges" || bad "a cloud session's post-merge failed"
never "and leaves the release to a Mac" "script/release"
never "and has no worktrees to clear" "scripts/local-cleanup.sh"
touch -t 202001010000 "$work/clone/latchkey-ci/started"
stage pre-merge 7 && bad "pre-merge passed though start ran long ago" || ok "pre-merge fails when start ran over a day ago"

[ "$fails" = 0 ] || exit 1
