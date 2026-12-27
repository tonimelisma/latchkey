#!/bin/sh
# Builds, signs and publishes the relay's image and that of the intake for problem reports, for Intel
# and Arm servers, from the commit checked out: ghcr.io/tonimelisma/latchkey-relay and
# latchkey-intake, tagged with the commit. `latest`, which servers follow, moves only once both are
# signed and their signatures were checked against relay/image-signing-key.pub, as a server checks them.
#
# The signing key, latchkey-image-signing, never leaves the release Key Vault: the vault signs, with
# the Azure CLI's sign-in (`az login`). Each signature is also in Sigstore's public log.
# Run by script/release, through script/with-docker. Needs gh signed in with write:packages.
set -eu
cd "$(dirname "$0")/.."
: "${LATCHKEY_KEYVAULT_RELEASE:?set it to the release vault\'s name}"
key=azurekms://$LATCHKEY_KEYVAULT_RELEASE.vault.azure.net/latchkey-image-signing
public=relay/image-signing-key.pub
[ -f "$public" ] || { echo "images: $public is missing, so no server could check a signature" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "images: the checkout has uncommitted changes" >&2; exit 1; }
commit=$(git rev-parse HEAD)
owner=ghcr.io/tonimelisma

work=$(mktemp -d)
builder=latchkey-release-$$
finish() {
  docker buildx rm "$builder" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM
# The registry's sign-in lives in a folder of this run's own, beside the settings Docker was given.
[ ! -f "${DOCKER_CONFIG:-$HOME/.docker}/config.json" ] || cp "${DOCKER_CONFIG:-$HOME/.docker}/config.json" "$work/config.json"
export DOCKER_CONFIG="$work"
gh auth token | docker login ghcr.io --username tonimelisma --password-stdin >/dev/null
GOBIN=$work go install github.com/sigstore/cosign/v3/cmd/cosign@v3.1.3 # the version servers check with
docker buildx create --name "$builder" --driver docker-container >/dev/null

publish() { # <image> <Dockerfile>
  docker buildx build --builder "$builder" --platform linux/amd64,linux/arm64 --push \
    --provenance mode=max --sbom true --metadata-file "$work/$1.json" \
    --build-arg "VERSION=$(printf %.12s "$commit")" \
    --label "org.opencontainers.image.revision=$commit" \
    --label org.opencontainers.image.source=https://github.com/tonimelisma/latchkey \
    --tag "$owner/$1:$commit" --file "$2" relay
  digest=$(jq -r '."containerimage.digest"' "$work/$1.json")
  case $digest in sha256:*) ;; *) echo "images: the build of $1 gave no digest" >&2; exit 1 ;; esac
  "$work/cosign" sign --yes --key "$key" "$owner/$1@$digest"
  "$work/cosign" verify --key "$public" "$owner/$1@$digest" >/dev/null
  echo "$digest" >"$work/$1.digest"
}
publish latchkey-relay relay/Dockerfile
publish latchkey-intake relay/Dockerfile.intake
for image in latchkey-relay latchkey-intake; do
  digest=$(cat "$work/$image.digest")
  docker buildx imagetools create --tag "$owner/$image:latest" "$owner/$image@$digest"
  now=$(docker buildx imagetools inspect "$owner/$image:latest" --format '{{.Manifest.Digest}}')
  [ "$now" = "$digest" ] || { echo "images: latest of $image is $now, not the signed $digest" >&2; exit 1; }
  echo "Published $owner/$image@$digest"
done
