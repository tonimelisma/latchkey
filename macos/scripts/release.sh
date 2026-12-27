#!/bin/sh
# Builds, signs and publishes the Mac app of the commit checked out as the GitHub release
# mac-<x.y.z>: Latchkey.dmg for people, and Sparkle's archive with its feed for the installed
# copies, which update themselves from it (spec 001 FR-072, FR-072c). Run by script/release.
#
# The app is signed with the team in Config/Local.xcconfig and its certificate in the login keychain,
# always the same: macOS ties the permissions people gave Latchkey to it. The update's signature
# is made with the key latchkey-sparkle-private-key from the release Key Vault that
# LATCHKEY_KEYVAULT_RELEASE names (`az login`); it goes from there to sign_update's standard
# input, never to a file or a command line.
# Nothing newer to release (a newer commit already has a number): exit 0.
set -eu
cd "$(dirname "$0")/.."
: "${LATCHKEY_KEYVAULT_RELEASE:?set it to the release vault\'s name}"
grep -q '^SPARKLE_PUBLIC_ED_KEY = [A-Za-z0-9+/=]\{40,\}' Config/Base.xcconfig ||
  { echo "release: SPARKLE_PUBLIC_ED_KEY is empty, so installed copies couldn't check this release" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "release: the checkout has uncommitted changes" >&2; exit 1; }
key=$(az keyvault secret show --vault-name "$LATCHKEY_KEYVAULT_RELEASE" -n latchkey-sparkle-private-key --query value -o tsv) ||
  { echo "release: the update key couldn't be read from the release Key Vault (az login?)" >&2; exit 1; }

rc=0
version=$(../scripts/release-tag.sh mac-) || rc=$?
[ "$rc" != 3 ] || { echo "release: a newer commit is already released; nothing to do"; exit 0; }
[ "$rc" = 0 ] || exit "$rc"
VERSION=$version scripts/package.sh

archive=$PWD/build/Latchkey-$version.zip
feed=$PWD/build/appcast.xml
ditto -c -k --keepParent build/DerivedData/Build/Products/Release/Latchkey.app "$archive"
signature=$(printf '%s' "$key" |
  build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file - "$archive" |
  sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
[ -n "$signature" ] || { echo "release: sign_update gave no signature" >&2; exit 1; }
scripts/appcast.sh "$version" "https://github.com/tonimelisma/latchkey/releases/download/mac-$version/Latchkey-$version.zip" \
  "$(stat -f %z "$archive")" "$signature" >"$feed"
scripts/publish.sh "$version" "$archive" "$feed"
