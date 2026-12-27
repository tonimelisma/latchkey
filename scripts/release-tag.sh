#!/bin/sh
# Prints this commit's release number and makes sure GitHub has its tag, <prefix><x.y.z>. Releases
# are tags on commits, so git settles which session gets which number (decided 2026-11-04: two
# sessions bumping the version file both made 0.8.112, and a rebase drops the second, identical bump
# without a conflict).
# Usage: scripts/release-tag.sh <prefix>   (mac- for the Mac app, linux- for the Linux program)
# Run by the release scripts (macos/scripts/release.sh, linux/scripts/release.sh), which
# run on a Mac: a cloud session's proxy refuses tag pushes.
# The commit must be GitHub's main exactly. RELEASE_TAG_ON_MAIN=1 (script/release) relaxes that to
# "a commit on main": main may have moved on while the release waited for its turn. Then a commit
# older than one already released gets no number (exit 3, nothing printed), so numbers always rise
# along main. A commit that already has such a tag keeps it, so
# installing it again gives the same number. Otherwise the commit's own `release-series` file (a
# line `<program> <major.minor>`, for example `mac 0.8`) names the series: when it is newer than the
# highest such tag's, the number is <series>.0 (the first release of a series is started by editing
# that line); when it is the same, the highest tag's patch + 1; an older series is refused. GitHub
# refuses a tag name that's taken; then the tags are fetched again and the next number is tried.
set -eu
prefix=${1:?usage: scripts/release-tag.sh <prefix>}
cd "$(dirname "$0")/.."
head=$(git rev-parse HEAD)
program=${prefix%-}
series=$(git show HEAD:release-series 2>/dev/null | awk -v p="$program" '$1 == p { print $2 }')
if ! printf '%s\n' "$series" | grep -Eqx '[0-9]+\.[0-9]+'; then
  echo "release-tag: release-series names no series (major.minor) for $program in this commit" >&2
  exit 1
fi
# newer <a> <b>: whether major.minor a is newer than b, compared as numbers.
newer() { awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, "."); exit !(x[1] + 0 > y[1] + 0 || (x[1] + 0 == y[1] + 0 && x[2] + 0 > y[2] + 0)) }'; }
attempt=0
while :; do
  attempt=$((attempt + 1))
  # GitHub's tags replace this checkout's: a local tag of the same name may be stale.
  # Twice: script/release releases side by side, and two fetches of a main that just moved can meet
  # at the same ref, which git refuses.
  git fetch -q origin main "+refs/tags/$prefix*:refs/tags/$prefix*" ||
    { sleep 1; git fetch -q origin main "+refs/tags/$prefix*:refs/tags/$prefix*"; }
  if [ "${RELEASE_TAG_ON_MAIN:-}" = 1 ]; then
    if ! git merge-base --is-ancestor "$head" refs/remotes/origin/main; then
      echo "release-tag: this commit isn't on GitHub's main" >&2
      exit 1
    fi
  elif [ "$head" != "$(git rev-parse refs/remotes/origin/main)" ]; then
    echo "release-tag: this commit isn't GitHub's main; push it to main first (rebase onto origin/main and retest if main moved)" >&2
    exit 1
  fi
  mine=$(git tag --points-at HEAD --list "${prefix}[0-9]*" --sort=-v:refname | head -1)
  if [ -n "$mine" ]; then
    echo "${mine#"$prefix"}"
    exit 0
  fi
  if [ -n "$(git tag --contains HEAD --list "${prefix}[0-9]*" | head -1)" ]; then
    echo "release-tag: a newer commit on main is already released as $(git tag --contains HEAD --list "${prefix}[0-9]*" --sort=v:refname | head -1); this one gets no number" >&2
    exit 3
  fi
  last=$(git tag --list "${prefix}[0-9]*" --sort=-v:refname | head -1)
  v=${last#"$prefix"}
  if [ -z "$last" ] || newer "$series" "${v%.*}"; then
    next=$series.0
  elif [ "$series" = "${v%.*}" ]; then
    next=$series.$((${v##*.} + 1))
  else
    echo "release-tag: release-series names $program $series, older than the released $last; name $program ${v%.*} or newer" >&2
    exit 1
  fi
  if git tag "$prefix$next" HEAD 2>/dev/null; then
    if git push -q origin "refs/tags/$prefix$next" 2>/dev/null; then
      echo "$next"
      exit 0
    fi
    git tag -d "$prefix$next" >/dev/null
  fi
  if [ "$attempt" -ge 5 ]; then
    echo "release-tag: GitHub refused $prefix$next and four numbers before it; try again in a moment" >&2
    exit 1
  fi
done
