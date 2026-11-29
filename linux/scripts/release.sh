#!/bin/sh
# Builds, signs, and publishes the server program as GitHub release linux-<x.y.z> (spec 010
# plan D12): latchkey-linux-amd64 and -arm64, each with its .sig, and SHA256SUMS for install.sh.
#   scripts/release.sh build     tag the commit, build and sign into build/ (build/TAG names the tag)
#   scripts/release.sh publish   publish what build/ holds as that tag's release
#   scripts/release.sh           both
# .github/workflows/linux-release.yml runs the two stages apart, so each binary's build provenance
# attestation is made between them and the release never appears without it (FR-1060); it runs
# after every change to linux/ reaches main (or when a session asks for it with
# repository_dispatch "linux-release"). There SERVER_SIGNING_KEY comes from the release Key
# Vault, fetched by the workflow's first step, GH_TOKEN is the workflow's token, and
# RELEASE_TAG_ON_MAIN=1 lets it release a commit main has meanwhile moved past
# (scripts/release-tag.sh). Elsewhere (a developer's Mac) it reads the key from the release vault
# LATCHKEY_KEYVAULT_RELEASE names (docs/development.md, "Maintainer setup"), with the Azure CLI's
# sign-in (`az login`); such a release has no attestation, so the workflow is the way to release.
# Publishes only a clean checkout of a commit on main, so every release is code that's on main.
# Nothing newer to release (a newer commit already has a number): exit 0 without build/TAG.
set -eu
stage=${1:-all}
case $stage in build | publish | all) ;; *) echo "usage: scripts/release.sh [build|publish]" >&2; exit 2 ;; esac
cd "$(dirname "$0")/.."

publish() {
  tag=$(cat build/TAG)
  version=${tag#linux-}
  gh release create "$tag" --verify-tag --latest=false --title "Latchkey for Linux servers $version" \
    --notes "Install on a server (as yourself, not root): \`curl -fsSL https://raw.githubusercontent.com/tonimelisma/latchkey/main/linux/install.sh | sh -s -- https://your-relay\`. Installed servers update themselves; each download's signature is checked against the key built into the program." \
    build/latchkey-linux-amd64 build/latchkey-linux-amd64.sig build/latchkey-linux-arm64 build/latchkey-linux-arm64.sig build/SHA256SUMS build/install.sh
  rm -rf build
  echo "Published $tag"
}

if [ "$stage" = publish ]; then
  [ -f build/TAG ] || { echo "release: nothing built (build/TAG is missing); run scripts/release.sh build first" >&2; exit 1; }
  publish
  exit 0
fi
rm -rf build # a TAG left from an earlier run must not be published

if [ -z "${SERVER_SIGNING_KEY:-}" ]; then
  [ -n "${LATCHKEY_KEYVAULT_RELEASE:-}" ] || { echo "release: set SERVER_SIGNING_KEY, or LATCHKEY_KEYVAULT_RELEASE to the release vault's name to read it with az" >&2; exit 1; }
  SERVER_SIGNING_KEY=$(az keyvault secret show --vault-name "$LATCHKEY_KEYVAULT_RELEASE" -n latchkey-server-signing-key --query value -o tsv) ||
    { echo "release: SERVER_SIGNING_KEY isn't set and couldn't be read from Key Vault $LATCHKEY_KEYVAULT_RELEASE (az login?)" >&2; exit 1; }
fi
[ -n "$SERVER_SIGNING_KEY" ] || { echo "release: SERVER_SIGNING_KEY is empty" >&2; exit 1; }
# Only the signing step gets the key; nothing else this script runs inherits it.
signing_key=$SERVER_SIGNING_KEY
unset SERVER_SIGNING_KEY
if [ "${RELEASE_ALLOW_DIRTY:-}" != 1 ]; then
  [ -z "$(git status --porcelain)" ] || { echo "release: the checkout has uncommitted changes" >&2; exit 1; }
  git fetch -q origin main
  if [ "${RELEASE_TAG_ON_MAIN:-}" = 1 ]; then
    git merge-base --is-ancestor HEAD origin/main || { echo "release: HEAD isn't on origin/main" >&2; exit 1; }
  else
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "release: HEAD isn't origin/main" >&2; exit 1; }
  fi
fi
# The number is this commit's tag, linux-<x.y.z>, given or reused (decided 2026-11-04: releases are
# tags on commits, so two sessions never publish the same number). The release goes on that tag.
prefix=linux-
rc=0
version=$(../scripts/release-tag.sh "$prefix") || rc=$?
if [ "$rc" = 3 ]; then
  echo "release: a newer commit is already released; nothing to do"
  exit 0
fi
[ "$rc" = 0 ] || exit "$rc"
tag=$prefix$version
if gh release view "$tag" >/dev/null 2>&1; then
  echo "release: $tag is already published; this commit is released" >&2
  exit 1
fi

make build VERSION="$version"
SERVER_SIGNING_KEY=$signing_key go run ./cmd/sign "$version" build/latchkey-linux-amd64 build/latchkey-linux-arm64
(cd build && shasum -a 256 latchkey-linux-amd64 latchkey-linux-arm64 > SHA256SUMS) # the format sha256sum -c reads
cp install.sh build/install.sh
printf '%s\n' "$tag" > build/TAG
echo "Built $tag in build/"
[ "$stage" = build ] || publish
