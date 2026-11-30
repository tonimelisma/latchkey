#!/bin/sh
# Tests for script/stage post-merge against a stand-in for gh that answers GitHub's REST API from
# fixed runs (filtered by the query the script sends, then passed through its --jq with jq), and
# stand-ins for sleep and date so no wait takes real time.
# Run: scripts/tests/stage_test.sh (or `make -C relay script-tests`). Needs jq.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
has() { if grep -qF -- "$2" "$work/out"; then ok "$1"; else bad "$1 (no line with '$2')"; fi; }
hasnt() { if grep -qF -- "$2" "$work/out"; then bad "$1 (a line with '$2')"; else ok "$1"; fi; }

mkdir "$work/bin"
# gh api [-H h] [-X m] [-f k=v]... <path> [--jq expr] [--paginate]
cat >"$work/bin/gh" <<'EOS'
#!/bin/sh
shift # api
path= jq=.
while [ $# -gt 0 ]; do
  case "$1" in
    -H | -X | -f) shift 2 ;;
    --jq) jq=$2; shift 2 ;;
    --paginate) shift ;;
    *) path=$1; shift ;;
  esac
done
param() { printf '%s\n' "${path#*\?}" | tr '&' '\n' | sed -n "s/^$1=//p" | sed 's/%3E%3D/>=/'; }
case "$path" in
  repos/o/r) echo '{"default_branch":"main"}' ;;
  repos/o/r/pulls/7) echo '{"merged":true,"merge_commit_sha":"m111","head":{"sha":"h111"},"title":"t"}' ;;
  repos/o/r/actions/runs\?*)
    jq --arg sha "$(param head_sha)" --arg event "$(param event)" --arg branch "$(param branch)" \
      --arg created "$(param created)" '{workflow_runs: [.[] |
        select(($sha == "" or .head_sha == $sha) and ($event == "" or .event == $event) and
          ($branch == "" or .head_branch == $branch) and
          ($created == "" or .created_at >= ($created | ltrimstr(">="))))]}' "$STAGE_TEST_RUNS" ;;
  repos/o/r/releases*) echo '[]' ;;
  repos/o/r/pulls\?*) echo '[]' ;;
  repos/o/r/branches*) echo '[{"name":"main"}]' ;;
  *) echo "gh stand-in: unexpected $path" >&2; exit 1 ;;
esac | jq -r "$jq"
EOS
printf '#!/bin/sh\n' >"$work/bin/sleep"
# date +%s: 100 seconds later on every call.
cat >"$work/bin/date" <<EOS
#!/bin/sh
n=\$(cat "$work/clock" 2>/dev/null || echo 0); n=\$((n + 100)); echo "\$n" >"$work/clock"; echo "\$n"
EOS
chmod +x "$work/bin/gh" "$work/bin/sleep" "$work/bin/date"

# run(name, conclusion of the release this merge's CI triggered, of the next merge's): the merge
# m111's CI ran 10:00 to 10:20; the next merge n222 landed at 10:05, so the release runs CI's run
# on m111 triggered at 10:20 carry n222 as their head commit (GitHub gives a workflow_run run the
# default branch's newest commit), and n222's own CI triggered its releases at 10:30.
run() {
  release() { # <workflow> <head> <title sha> <created> <conclusion>
    printf '{"name":"%s","event":"workflow_run","head_branch":"main","head_sha":"%s","display_title":"%s %s","created_at":"%s","run_started_at":"%s","updated_at":"%s","status":"completed","conclusion":"%s","html_url":"u"}' \
      "$1" "$2" "$1" "$3" "$4" "$4" "$4" "$5"
  }
  {
    echo '['
    echo '{"name":"CI","event":"push","head_branch":"main","head_sha":"m111","display_title":"t","created_at":"2026-11-28T10:00:00Z","run_started_at":"2026-11-28T10:00:00Z","updated_at":"2026-11-28T10:20:00Z","status":"completed","conclusion":"success","html_url":"u"},'
    echo '{"name":"CI","event":"push","head_branch":"main","head_sha":"n222","display_title":"u","created_at":"2026-11-28T10:05:00Z","run_started_at":"2026-11-28T10:05:00Z","updated_at":"2026-11-28T10:30:00Z","status":"completed","conclusion":"success","html_url":"u"},'
    release "mac tag" m000 m000 2026-11-28T09:50:00Z success
    echo ','
    for w in "mac tag" "linux release"; do
      release "$w" n222 m111 2026-11-28T10:20:05Z "$1"
      echo ','
      release "$w" n222 n222 2026-11-28T10:30:05Z "$2"
      echo ','
    done
    release "relay image" n222 m111 2026-11-28T10:20:05Z skipped
    echo ']'
  } >"$work/runs.json"
  rm -f "$work/clock"
  (cd "$work" && PATH="$work/bin:$PATH" GH_REPO=o/r STAGE_TEST_RUNS="$work/runs.json" STAGE_TIMEOUT=100000 \
    "$root/script/stage" post-merge 7 >"$work/out" 2>&1)
}

run success failure
code=$?
if [ "$code" = 0 ]; then ok "post-merge passes when this merge's releases passed and main moved on"; else bad "post-merge exited $code:
$(cat "$work/out")"; fi
has "it reports this merge's mac release" "  mac tag: success"
has "and its Linux release" "  linux release: success"
has "and the skipped relay image" "  relay image: skipped"
hasnt "never the next merge's releases" "failure"

run failure success
code=$?
if [ "$code" = 1 ]; then ok "post-merge fails when this merge's release failed, though the next merge's passed"; else bad "post-merge exited $code, wanted 1:
$(cat "$work/out")"; fi
has "it reports the failed release" "  mac tag: failure"

# The other half of the match: every workflow CI triggers ends its run's title with the commit CI
# tested, which is what post-merge looks for.
for f in $(grep -l '^  workflow_run:' "$root"/.github/workflows/*.yml); do
  # shellcheck disable=SC2016 # the workflow's own expression, matched literally
  if grep -qxF "run-name: $(sed -n 's/^name: //p' "$f") \${{ github.event.workflow_run.head_sha || github.sha }}" "$f"; then
    ok "$(basename "$f")'s run title ends with the commit CI tested"
  else
    bad "$(basename "$f") needs run-name: <its name> \${{ github.event.workflow_run.head_sha || github.sha }}"
  fi
done

[ "$fails" = 0 ] || exit 1
