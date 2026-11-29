#!/bin/sh
# Tests for scripts/release-tag.sh in temporary repositories sharing one "origin", standing in for
# two sessions releasing at once.
# Run: scripts/tests/release_tag_test.sh (or `make -C relay script-tests`).
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$3', got '$2')"; fi; }
g() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

g init -q --bare "$work/origin.git"
clone() { # <dir>
  g clone -q "$work/origin.git" "$work/$1" 2>/dev/null
  mkdir -p "$work/$1/scripts"
  cp "$root/scripts/release-tag.sh" "$work/$1/scripts/release-tag.sh"
}
commit() { # <dir> <text>: a commit pushed to main
  echo "$2" >>"$work/$1/file.txt"
  g -C "$work/$1" add file.txt
  g -C "$work/$1" commit -q -m "$2"
  g -C "$work/$1" push -q origin HEAD:main
}
series() { # <dir> <lines>: a commit to main whose release-series file holds these lines
  printf '%s\n' "$2" >"$work/$1/release-series"
  g -C "$work/$1" add release-series
  g -C "$work/$1" commit -q -m "series"
  g -C "$work/$1" push -q origin HEAD:main
}
release() { (cd "$work/$1" && scripts/release-tag.sh "$2" 2>"$work/err"); }
tag_of() { g -C "$work/origin.git" rev-parse "refs/tags/$1^{commit}" 2>/dev/null; }

clone a
commit a one

# --- the series comes from the commit's release-series file ---
is "with no release-series file, nothing is released" "$(release a mac-)" ""
grep -q "names no series" "$work/err" && ok "and says why" || bad "and says why"
series a "mac 0.8"
is "the first release of a series is <series>.0" "$(release a mac-)" "0.8.0"
is "its tag is on GitHub's copy, on that commit" "$(tag_of mac-0.8.0)" "$(g -C "$work/a" rev-parse HEAD)"

# --- the same commit keeps its number ---
is "releasing the same commit again reuses its number" "$(release a mac-)" "0.8.0"

# --- the next commit gets the next number, compared as numbers ---
commit a two
is "the next commit is the next patch" "$(release a mac-)" "0.8.1"
n=2
while [ "$n" -le 9 ]; do
  commit a "patch $n"
  release a mac- >/dev/null
  n=$((n + 1))
done
is "the patches reach 9" "$(g -C "$work/origin.git" tag --list 'mac-*' --sort=-v:refname | head -1)" "mac-0.8.9"
commit a three
is "and 9 is followed by 10, not text order" "$(release a mac-)" "0.8.10"

# --- each kind of release counts on its own ---
is "a program the file doesn't name gets no number" "$(release a linux-)" ""
grep -q "names no series (major.minor) for linux" "$work/err" && ok "and says which" || bad "and says which"
series a "mac 0.8
linux 0.1"
is "another program counts separately" "$(release a linux-)" "0.1.0"
is "and the first goes on from its own last number" "$(release a mac-)" "0.8.11"

# --- a new series is started by editing its line ---
series a "mac 0.10
linux 0.1"
is "a newer series starts at .0 (0.10 is newer than 0.8: compared as numbers)" "$(release a mac-)" "0.10.0"
commit a four
is "and goes on from there" "$(release a mac-)" "0.10.1"
is "the other program's series is untouched" "$(release a linux-)" "0.1.1"
series a "mac 0.9
linux 0.1"
got=$(cd "$work/a" && scripts/release-tag.sh mac- 2>"$work/err"; echo "exit $?")
is "a series older than the released one is refused" "$got" "exit 1"
grep -q "older than the released mac-0.10.1" "$work/err" && ok "and says why" || bad "and says why"
is "and gets no tag" "$(g -C "$work/origin.git" tag --points-at HEAD --list 'mac-*')" ""
series a "mac 1.0
linux 0.1"
is "a new major starts at .0 too" "$(release a mac-)" "1.0.0"

# --- only code that is on main is released ---
echo local >>"$work/a/file.txt"
g -C "$work/a" commit -q -am "not pushed"
is "a commit not on GitHub's main gets no number" "$(release a mac-)" ""
grep -q "isn't GitHub's main" "$work/err" && ok "and says why" || bad "and says why"
g -C "$work/a" push -q origin HEAD:main

# --- two sessions at once: the one that loses the race takes the next number ---
clone b
g -C "$work/b" pull -q origin main
is "b starts on the same main" "$(g -C "$work/b" rev-parse HEAD)" "$(g -C "$work/a" rev-parse HEAD)"
# b's list of tags is fetched before a's tag exists: a stand-in git skips b's first tag fetch.
mkdir -p "$work/bin"
real=$(command -v git)
cat >"$work/bin/git" <<EOF
#!/bin/sh
case " \$* " in *" fetch "*) if [ -f "$work/stale" ]; then rm -f "$work/stale"; exit 0; fi ;; esac
exec "$real" "\$@"
EOF
chmod +x "$work/bin/git"
commit a five
g -C "$work/b" pull -q origin main
first=$(release a mac-)
is "a releases first" "$first" "1.0.1"
g -C "$work/b" tag -d mac-1.0.1 >/dev/null 2>&1
touch "$work/stale"
second=$(cd "$work/b" && PATH="$work/bin:$PATH" scripts/release-tag.sh mac- 2>"$work/err")
is "b, on the same commit, finds a's tag and reuses it" "$second" "1.0.1"

# a releases its commit; b's next release starts from a list of tags without a's.
commit a six
is "a releases its commit" "$(release a mac-)" "1.0.2"
commit a "six again"
g -C "$work/b" pull -q origin main
g -C "$work/b" tag -d mac-1.0.2 >/dev/null 2>&1
touch "$work/stale"
got=$(cd "$work/b" && PATH="$work/bin:$PATH" scripts/release-tag.sh mac- 2>"$work/err")
is "a number taken meanwhile is refused by GitHub and the next one is used" "$got" "1.0.3"
is "the taken number still points at a's commit" "$(tag_of mac-1.0.2)" "$(g -C "$work/b" rev-parse HEAD~1)"
is "the new number points at b's commit" "$(tag_of mac-1.0.3)" "$(g -C "$work/b" rev-parse HEAD)"

# --- the workflows: a commit on main that main has moved past ---
g -C "$work/a" pull -q origin main
commit a seven
behind=$(g -C "$work/a" rev-parse HEAD)
commit a eight
g -C "$work/a" checkout -q --detach "$behind"
is "without RELEASE_TAG_ON_MAIN, a commit behind main gets no number" "$(release a mac-)" ""
got=$(cd "$work/a" && RELEASE_TAG_ON_MAIN=1 scripts/release-tag.sh mac- 2>"$work/err")
is "with it, a commit on main but behind its tip gets the next number" "$got" "1.0.4"
is "on that commit" "$(tag_of mac-1.0.4)" "$behind"
g -C "$work/a" checkout -q main && g -C "$work/a" pull -q origin main
commit a nine
older=$(g -C "$work/a" rev-parse HEAD)
commit a ten
is "the tip is released" "$(release a mac-)" "1.0.5"
g -C "$work/a" checkout -q --detach "$older"
got=$(cd "$work/a" && RELEASE_TAG_ON_MAIN=1 scripts/release-tag.sh mac- 2>"$work/err"; echo "exit $?")
is "a commit older than a released one gets no number (exit 3)" "$got" "exit 3"
echo local >>"$work/a/file.txt"
g -C "$work/a" commit -q -am "off main"
got=$(cd "$work/a" && RELEASE_TAG_ON_MAIN=1 scripts/release-tag.sh mac- 2>"$work/err"; echo "exit $?")
is "a commit that isn't on main gets no number even so" "$got" "exit 1"

[ "$fails" -eq 0 ] && echo "release_tag_test: all passed" || { echo "release_tag_test: $fails failed"; exit 1; }
