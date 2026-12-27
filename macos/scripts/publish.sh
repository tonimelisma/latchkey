#!/bin/sh
# Publishes the installed release's disk image on GitHub (spec 001 FR-670): release mac-<version>
# with the asset Latchkey.dmg, so https://github.com/tonimelisma/latchkey/releases/latest/download/Latchkey.dmg
# is always the newest Mac app. install.sh runs it after an install passed its checks.
#   scripts/publish.sh <version> [asset…]
# The assets after the version (release.sh: Sparkle's update archive and appcast.xml,
# FR-072c) go with it; when the release already exists, they are added to it (replacing ones of
# the same name), so the feed is published whichever of release.sh and install.sh publishes first.
# The app is signed for development, not notarized (no Developer ID yet; decided 2026-11-09): a
# downloaded copy opens after Privacy & Security → Open Anyway, once.
# Refuses an image that holds one of the deployment's private values (the relay's address, the
# server's names), or this Mac's home or temporary folder (compiled code keeps its build paths). The signer's name and team ID are in every signed app's signature; the maintainer chose
# to publish them (2026-11-09).
# Only the newest three Mac releases are kept, so GitHub's list of 50 newest releases, which the
# Linux program and its installer read, always has Linux releases in it; older tags stay.
set -eu
VERSION=${1:?usage: scripts/publish.sh <version> [asset…]}
shift
for asset in "$@"; do
  case $asset in /*) ;; *) echo "publish: give $asset as a full path" >&2; exit 1 ;; esac
  [ -f "$asset" ] || { echo "publish: $asset is missing" >&2; exit 1; }
done
cd "$(dirname "$0")/.."
DMG=build/Latchkey-$VERSION.dmg
TAG=mac-$VERSION
KEEP=3
[ -f "$DMG" ] || { echo "publish: $DMG is missing" >&2; exit 1; }
work=$(mktemp -d)
mnt="$work/mnt"
cleanup() {
  [ -d "$mnt" ] && hdiutil detach -quiet "$mnt" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT INT TERM

# The private values, read from the gitignored files that hold them.
top=$(git rev-parse --show-toplevel)
main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
private_file() {
  for dir in "$top" "$main"; do
    [ -f "$dir/$1" ] && { printf '%s\n' "$dir/$1"; return; }
  done
  return 0
}
env_file=$(private_file .env)
xc_file=$(private_file macos/Config/Local.xcconfig)
values=""
if [ -n "$env_file" ]; then
  for name in DEPLOY_HOST DEPLOY_VM DEPLOY_PROJECT; do
    v=$(sed -n "s/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}$name=//p" "$env_file" | tail -1 |
      sed "s/[[:space:]]*\$//; s/^[\"']//; s/[\"']\$//")
    [ ${#v} -ge 6 ] && values="$values$name=$v
"
  done
fi
if [ -n "$xc_file" ]; then
  v=$(sed -n 's/^[[:space:]]*LATCHKEY_DEFAULT_RELAY_HOST[[:space:]]*=[[:space:]]*//p' "$xc_file" | tail -1 |
    sed 's|[[:space:]]*//.*$||; s/[[:space:]]*$//')
  [ ${#v} -ge 6 ] && values="${values}LATCHKEY_DEFAULT_RELAY_HOST=$v
"
fi

values="${values}the home folder=$HOME
the temporary folder=$(getconf DARWIN_USER_TEMP_DIR | sed 's|/T/*$||')
"

mkdir -p "$mnt"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mnt" "$DMG" || {
  echo "publish: couldn't open $DMG to check it (is it open elsewhere?)" >&2
  exit 1
}
found=0
printf '%s' "$values" | while IFS='=' read -r name value; do
  [ -n "$name" ] || continue
  if grep -r -a -i -q -F -- "$value" "$mnt" 2>/dev/null; then
    echo "publish: the disk image contains $name; not publishing" >&2
    exit 1
  fi
done || found=1
hdiutil detach -quiet "$mnt"
rmdir "$mnt"
[ "$found" = 0 ] || exit 1

if gh release view "$TAG" >/dev/null 2>&1; then
  if [ $# -gt 0 ]; then
    gh release upload "$TAG" --clobber "$@"
    echo "publish: $TAG was already published; added $*"
  else
    echo "publish: $TAG is already published"
  fi
  exit 0
fi

cp "$DMG" "$work/Latchkey.dmg"
NOTES="Download **Latchkey.dmg** below, open it, and drag Latchkey to Applications. Needs a Mac with Apple silicon and macOS 26 or later.

The first time you open it, macOS says it can't check Latchkey (it isn't notarized by Apple yet). Click **Done**, open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to Latchkey, and confirm. After that it opens like any app. Each new version you download asks this once again.

Latchkey's menu tells you when a newer version is out. How to set it up: https://github.com/tonimelisma/latchkey#get-started"
gh release create "$TAG" --verify-tag --latest --title "Latchkey $VERSION" --notes "$NOTES" "$work/Latchkey.dmg" "$@"
echo "publish: published $TAG"

# Older Mac releases go (their tags stay).
gh release list --limit 200 --json tagName --jq '.[].tagName' | sed -n 's/^mac-//p' |
  sort -t. -k1,1nr -k2,2nr -k3,3nr | tail -n +$((KEEP + 1)) | while read -r old; do
  gh release delete "mac-$old" --yes && echo "publish: removed the older release mac-$old (tag kept)"
done
