#!/bin/sh
# Every Mac test suite that opens web pages is listed, so it runs one at a time.
# Run: scripts/tests/suite_lists_test.sh (or `make -C relay script-tests`).
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

# Every Mac test suite that opens web pages runs one at a time (One missing from
# page-suites.txt ran beside the unit tests and failed at random for three CI rounds).
if out=$(python3 "$root/macos/scripts/shard-suites.py" check); then
  ok "the Mac test suites that open pages are listed ($out)"
else
  bad "macos/scripts/shard-suites.py check: $out"
fi
# The check sees a page suite left out: a copy without LockedBrowserTests in page-suites.txt fails.
tmp=$(mktemp -d)
mkdir -p "$tmp/macos"
cp -R "$root/macos/scripts" "$root/macos/Tests" "$tmp/macos/"
grep -vx 'LockedBrowserTests' "$root/macos/scripts/page-suites.txt" > "$tmp/macos/scripts/page-suites.txt"
grep -v ' LockedBrowserTests$' "$root/macos/scripts/suite-seconds.txt" > "$tmp/macos/scripts/suite-seconds.txt"
if out=$(python3 "$tmp/macos/scripts/shard-suites.py" check); then
  bad "shard-suites.py check passed with LockedBrowserTests left out of page-suites.txt"
elif printf '%s' "$out" | grep -q '^LockedBrowserTests .*opens pages'; then
  ok "shard-suites.py check fails for a page suite left out"
else
  bad "shard-suites.py check failed without naming LockedBrowserTests: $out"
fi
rm -rf "$tmp"

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
