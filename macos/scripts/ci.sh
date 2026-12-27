#!/bin/sh
# Every check of the Mac app (script/ci, part "mac"): lint, build, and all its tests. Works in
# build/ci, which stays for the next run's compilation. Signed as Config/Local.xcconfig says, or ad
# hoc without a team there.
#
# The tests don't all run together (decided 2026-11-25): dozens of web pages in one program share its
# one main thread, so a page's events come late and steps pass their limits (a click took 2 s
# alone, 18 s among 70 pages). So first the unit tests, then the tests of short time limits with
# nothing beside them (scripts/quiet-suites.txt), then the ones with pages or time limits
# (page-suites.txt, timing-suites.txt), one at a time in each of PROGRAMS programs side by side. These
# mostly wait, so more programs than cores is right: 3 took 518 s, 8 took 185 s with the processor
# three quarters idle, and 12 left less memory for other work (measured 2026-12-26). When the groups
# no longer end together: scripts/shard-suites.py measured build/ci/results.
set -eu
cd "$(dirname "$0")/.."
PROGRAMS=${PROGRAMS:-10}
out=build/ci
results=$out/results
rm -rf "$results"
mkdir -p "$results"

swift format lint --strict -r App Shared Helper Tests
../scripts/link-local-files.sh
xcodegen generate --quiet

signing=
grep -q '^ *DEVELOPMENT_TEAM *= *[A-Z0-9]' Config/Local.xcconfig 2>/dev/null ||
  signing="CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="
echo "== build"
# shellcheck disable=SC2086 # signing is split into its words on purpose
xcodebuild -project Latchkey.xcodeproj -scheme Latchkey -destination 'platform=macOS' -derivedDataPath "$out" \
  COMPILATION_CACHE_ENABLE_CACHING=YES $signing build-for-testing -quiet
run=$(find "$out/Build/Products" -maxdepth 1 -name '*.xctestrun' | head -1)

# tests <name> [xcodebuild option…]: runs them; prints how many passed, and each failure with why.
tests() {
  name=$1
  shift
  code=0
  xcodebuild test-without-building -xctestrun "$run" -destination 'platform=macOS' -derivedDataPath "$out/$name" \
    -resultBundlePath "$results/$name.xcresult" "$@" >"$results/$name.log" 2>&1 || code=$?
  xcrun xcresulttool get test-results summary --path "$results/$name.xcresult" |
    jq -r --arg n "$name" '"\($n): passed \(.passedTests) failed \(.failedTests)", (.testFailures[]? | "FAILURE \(.testIdentifierString): \(.failureText)")' |
    cut -c1-3000 || tail -40 "$results/$name.log"
  return "$code"
}
# options <option> [suite…]: a line -<option>:LatchkeyTests/<suite> for each
options() {
  option=$1
  sed "s|^|-$option:LatchkeyTests/|"
}

bad=0
echo "== unit tests"
# shellcheck disable=SC2046 # one option per suite
tests unit $(cat scripts/page-suites.txt scripts/timing-suites.txt | options skip-testing) || bad=1
echo "== tests of short time limits, alone"
# shellcheck disable=SC2046 # the same
tests quiet -parallel-testing-enabled NO $(python3 scripts/shard-suites.py quiet | options only-testing) || bad=1
echo "== tests with web pages or time limits, one at a time in each of $PROGRAMS programs"
pids=
i=0
while [ "$i" -lt "$PROGRAMS" ]; do
  # shellcheck disable=SC2046 # the same
  tests "pages-$i" -parallel-testing-enabled NO $(python3 scripts/shard-suites.py "$PROGRAMS" "$i" | options only-testing) &
  pids="$pids $!"
  i=$((i + 1))
done
for pid in $pids; do wait "$pid" || bad=1; done
exit "$bad"
