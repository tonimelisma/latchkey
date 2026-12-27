#!/bin/sh
# Builds, signs and publishes the server program as GitHub release linux-<x.y.z> (spec 010):
# latchkey-linux-amd64 and -arm64, each with its .sig, and SHA256SUMS for install.sh.
# Then it downloads what was published and checks it as an installed server does (FR-1060).
# Run by script/release, for a commit on main whose checks passed.
#
# The signing key comes from the release vault LATCHKEY_KEYVAULT_RELEASE names (docs/development.md,
# "Maintainer setup"), with the Azure CLI's sign-in (`az login`), or from SERVER_SIGNING_KEY.
# RELEASE_TAG_ON_MAIN=1 lets it release a commit main has meanwhile moved past
# (scripts/release-tag.sh). Nothing newer to release (a newer commit already has a number): exit 0.
set -eu
cd "$(dirname "$0")/.."
rm -rf build

if [ -z "${SERVER_SIGNING_KEY:-}" ]; then
  [ -n "${LATCHKEY_KEYVAULT_RELEASE:-}" ] || { echo "release: set SERVER_SIGNING_KEY, or LATCHKEY_KEYVAULT_RELEASE to the release vault's name to read it with az" >&2; exit 1; }
  SERVER_SIGNING_KEY=$(az keyvault secret show --vault-name "$LATCHKEY_KEYVAULT_RELEASE" -n latchkey-server-signing-key --query value -o tsv) ||
    { echo "release: SERVER_SIGNING_KEY isn't set and couldn't be read from Key Vault $LATCHKEY_KEYVAULT_RELEASE (az login?)" >&2; exit 1; }
fi
[ -n "$SERVER_SIGNING_KEY" ] || { echo "release: SERVER_SIGNING_KEY is empty" >&2; exit 1; }
# Only the signing step gets the key; nothing else this script runs inherits it.
signing_key=$SERVER_SIGNING_KEY
unset SERVER_SIGNING_KEY
[ -z "$(git status --porcelain)" ] || { echo "release: the checkout has uncommitted changes" >&2; exit 1; }
# The number is this commit's tag, linux-<x.y.z>, given or reused (decided 2026-11-04: releases are
# tags on commits, so two sessions never publish the same number); it refuses a commit that isn't
# on main. The release goes on that tag.
rc=0
version=$(../scripts/release-tag.sh linux-) || rc=$?
if [ "$rc" = 3 ]; then
  echo "release: a newer commit is already released; nothing to do"
  exit 0
fi
[ "$rc" = 0 ] || exit "$rc"
tag=linux-$version
if gh release view "$tag" >/dev/null 2>&1; then
  echo "release: $tag is already published; this commit is released" >&2
  exit 1
fi

make build VERSION="$version"
SERVER_SIGNING_KEY=$signing_key go run ./cmd/sign "$version" build/latchkey-linux-amd64 build/latchkey-linux-arm64
(cd build && shasum -a 256 latchkey-linux-amd64 latchkey-linux-arm64 > SHA256SUMS) # the format sha256sum -c reads
cp install.sh build/install.sh
gh release create "$tag" --verify-tag --latest=false --title "Latchkey for Linux servers $version" \
  --notes "Install on a server (as yourself, not root): \`curl -fsSL https://raw.githubusercontent.com/tonimelisma/latchkey/main/linux/install.sh | sh -s -- https://your-relay\`. Installed servers update themselves; each download's signature is checked against the key built into the program." \
  build/latchkey-linux-amd64 build/latchkey-linux-amd64.sig build/latchkey-linux-arm64 build/latchkey-linux-arm64.sig build/SHA256SUMS build/install.sh

mkdir build/published
gh release download "$tag" --dir build/published
(cd build/published && shasum -a 256 -c SHA256SUMS)
go run ./cmd/sign verify "$version" build/published/latchkey-linux-amd64 build/published/latchkey-linux-arm64
rm -rf build
echo "Published $tag, and checked what was published"
