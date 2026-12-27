#!/bin/sh
# Tests for script/release (what it releases, from what, and what a failure does) in throwaway
# repositories, and for scripts/release-images.sh with stand-ins for docker, cosign and gh.
# Run: scripts/tests/release_test.sh (or `make -C relay script-tests`). Needs jq.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# --- script/release ---
git init -q --bare -b main "$work/origin"
git clone -q "$work/origin" "$work/repo" 2>/dev/null
cd "$work/repo" || exit 1
git checkout -q -b main 2>/dev/null
mkdir -p script scripts relay linux/scripts macos/scripts docs "$work/bin"
cp "$root/script/release" script/release
# Each program's own script only notes that it ran, where, and on which commit; it fails when told to.
stub() { printf '#!/bin/sh\necho "%s $(git rev-parse HEAD) $RELEASE_TAG_ON_MAIN" >>"%s/ran"\npwd >"%s/where"\n[ "${BREAK:-}" != %s ]\n' "$1" "$work" "$work" "$1" >"$2"; chmod +x "$2"; }
stub relay scripts/release-images.sh
stub linux linux/scripts/release.sh
stub mac macos/scripts/release.sh
printf '#!/bin/sh\nexec "$@"\n' >script/with-docker
printf '#!/bin/sh\n[ -z "${CI_FAILS:-}" ]\n' >script/ci
printf '#!/bin/sh\ncat "%s/image"\n' "$work" >scripts/image-commit.py
chmod +x script/* scripts/*
# gh release view <tag>: whether it was published.
printf '#!/bin/sh\ngrep -qx "$3" "%s/published"\n' "$work" >"$work/bin/gh"
chmod +x "$work/bin/gh"
PATH=$work/bin:$PATH
change() { for f in "$@"; do date +%s%N >>"$f/x"; echo "$f$(wc -l <"$f/x")" >>"$f/x"; done; git add -A; git commit -q -m c; git push -q origin main; }
change relay linux macos docs
released() { # everything up to here is released
  git tag "mac-0.1.$1"; git tag "linux-0.1.$1"; git push -q origin --tags
  printf 'mac-0.1.%s\nlinux-0.1.%s\n' "$1" "$1" >>"$work/published"
  git rev-parse HEAD >"$work/image"
}
plan() { script/release --plan "$@" 2>&1 | sed 's/^release: //; s/^[0-9a-f]*: //'; }
go() { rm -f "$work/ran"; script/release >"$work/out" 2>&1; }
ran() { sed 's/ .*//' "$work/ran" 2>/dev/null | tr '\n' ' '; }

: >"$work/published"
: >"$work/image"
is "everything is released the first time" "$(plan)" "relay linux mac"
released 0
is "nothing again when nothing changed" "$(plan)" "nothing changed since the last releases"
change docs
is "nor for documents" "$(plan)" "nothing changed since the last releases"
mkdir -p macos/Tests relay/cmd/e2e
for f in macos/Tests/ATests.swift macos/scripts/ci.sh macos/scripts/page-suites.txt relay/a_test.go relay/cmd/e2e/run.go relay/Makefile linux/a_test.go; do echo x >"$f"; done
git add -A; git commit -q -m tests; git push -q origin main
is "nor for tests and what runs them, which aren't in any program" "$(plan)" "nothing changed since the last releases"
change linux
is "only the program that changed" "$(plan)" "linux"
go
case $(cat "$work/where") in
  /tmp/* | /private/tmp/*) ok "it is built in a folder that says nothing about this Mac: programs keep their build paths" ;;
  *) bad "built in $(cat "$work/where")" ;;
esac
is "it is released" "$(ran)" "linux "
is "from the commit on main, which main may have moved past" "$(cat "$work/ran")" "linux $(git rev-parse origin/main) 1"
case $(cat "$work/where") in "$work/repo"*) bad "it was built in the working folder" ;; *) ok "in a checkout of its own" ;; esac
is "which is gone afterwards" "$(git worktree list | wc -l | tr -d ' ')" 1
[ -e "$(cat "$work/where")" ] && bad "the checkout is still there" || ok "with its folder"

change relay macos
(export BREAK=relay; go)
code=$?
is "one that fails doesn't hold up the others" "$(sort "$work/ran" | sed 's/ .*//' | tr '\n' ' ')" "linux mac relay "
is "and it ends with an error" "$code" 1
grep -q 'not released: relay' "$work/out" && ok "that names it" || bad "the failure isn't named: $(cat "$work/out")"

# The relay's stand-in, started first, ends only once the Mac app's, started last, has run.
printf '#!/bin/sh\nfor _ in $(seq 50); do ! grep -q mac "%s/ran" 2>/dev/null || exit 0; sleep 0.1; done\nexit 1\n' "$work" >scripts/release-images.sh
git commit -q -am "the relay waits"; change relay macos
go && ok "they are released side by side" || bad "one release waited for another: $(cat "$work/out")"

(export CI_FAILS=1; go)
is "nothing is released from a commit that didn't pass its checks" "$(ran)" ""
released 1
echo flags >linux/Makefile; git add -A; git commit -q -m flags; git push -q origin main
is "the Linux program's build flags do count" "$(plan)" "linux"
released 1b
sed -i.bak '/mac-0.1.1b/d' "$work/published"
is "a tag whose release never got out is finished" "$(plan)" "mac"
echo mac-0.1.1b >>"$work/published"

old=$(git rev-parse HEAD)
change macos
released 2
is "a commit older than the last release has nothing to release" "$(plan "$old")" "nothing changed since the last releases"
git checkout -q -b side
date >>macos/x
git commit -q -am side
is "a commit that isn't on main is refused" "$(plan side | sed 's/^[0-9a-f]* //')" "isn't on GitHub's main"
git checkout -q main
lock=$(git rev-parse --absolute-git-dir)/latchkey-release.lock
change macos
mkdir "$lock"
echo $$ >"$lock/pid"
go && bad "two releases ran at once" || ok "a second release at the same time is refused"
is "and builds nothing" "$(ran)" ""
echo 999999 >"$lock/pid"
go && ok "a lock left by a stopped release is cleared" || bad "a stopped release blocks the next: $(cat "$work/out")"

# --- scripts/release-images.sh ---
# Validates: FR-911
mkdir -p "$work/images/relay" "$work/images/scripts"
cd "$work/images" || exit 1
git init -q -b main
cp "$root/scripts/release-images.sh" scripts/
echo key >relay/image-signing-key.pub
git add -A
git commit -q -m c
commit=$(git rev-parse HEAD)
cat >"$work/bin/docker" <<EOS
#!/bin/sh
echo "docker \$*" >>"$work/calls"
case "\$*" in
  "login "*) cat >/dev/null ;;
  "buildx build"*) while [ "\$1" != --metadata-file ]; do shift; done; echo '{"containerimage.digest":"sha256:d1"}' >"\$2" ;;
  *"imagetools inspect"*) echo "\${NOW:-sha256:d1}" ;;
esac
EOS
printf '#!/bin/sh\necho token\n' >"$work/bin/gh"
# go install cosign: puts a stand-in there.
cat >"$work/bin/go" <<EOS
#!/bin/sh
printf '#!/bin/sh\necho "cosign \$*" >>"%s/calls"\n[ "\$1" != "\${BREAK:-}" ]\n' "$work" >"\$GOBIN/cosign"
chmod +x "\$GOBIN/cosign"
EOS
chmod +x "$work/bin/"*
images() { rm -f "$work/calls"; LATCHKEY_KEYVAULT_RELEASE=test-vault scripts/release-images.sh >"$work/out" 2>&1; }
images && ok "the images are published" || bad "release-images.sh failed: $(cat "$work/out")"
for image in latchkey-relay latchkey-intake; do
  name=ghcr.io/tonimelisma/$image
  build=$(grep "buildx build" "$work/calls" | grep -- "--tag $name:$commit")
  case $build in *"--platform linux/amd64,linux/arm64"*"--push"*) ok "$image is built for Intel and Arm, tagged with its commit" ;; *) bad "$image's build: $build" ;; esac
  case $build in *"org.opencontainers.image.revision=$commit"*) ok "$image names its commit" ;; *) bad "$image has no revision label" ;; esac
  grep -q "cosign sign --yes --key azurekms://test-vault.vault.azure.net/latchkey-image-signing $name@sha256:d1" "$work/calls" && ok "$image is signed by the vault" || bad "$image isn't signed by the vault"
  latest=$(grep -n "imagetools create --tag $name:latest" "$work/calls" | cut -d: -f1)
  checked=$(grep -n "cosign verify" "$work/calls" | tail -1 | cut -d: -f1)
  [ -n "$latest" ] && [ "$latest" -gt "$checked" ] && ok "$image becomes latest only after both signatures were checked" || bad "$image became latest too early"
done
for step in sign verify; do
  (export BREAK=$step; images) && bad "a failed $step was ignored" || ok "a failed $step ends it"
  grep -q "imagetools create" "$work/calls" && bad "latest moved after a failed $step" || ok "and leaves latest as it was"
done
rm relay/image-signing-key.pub
git commit -q -am "no key"
images && bad "published without a public key" || ok "without the public key nothing is built"
[ -e "$work/calls" ] && bad "it called docker first" || ok "nor uploaded"

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
