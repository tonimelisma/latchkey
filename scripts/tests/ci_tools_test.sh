#!/bin/sh
# CI's runner has every tool `make security` calls. ubuntu-latest has Go (setup-go), Docker and
# curl, but no uv, so the workflow sets up uv whenever the Makefile runs anything with uvx
# (CI was red from 2026-11-21 to 2026-11-22: "uvx: not found" in `make semgrep`).
# Run: scripts/tests/ci_tools_test.sh (or `make -C relay script-tests`).
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
fails=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }

if grep -q 'uvx' "$root/relay/Makefile"; then
  if grep -qE '^\s*- uses: astral-sh/setup-uv@[0-9a-f]{40} ' "$root/.github/workflows/ci.yml"; then
    ok "CI sets up uv, pinned to a commit, for the Makefile's uvx"
  else
    bad "relay/Makefile runs uvx but .github/workflows/ci.yml doesn't set up uv (astral-sh/setup-uv pinned to a commit SHA)"
  fi
else
  ok "the Makefile runs nothing with uvx"
fi

# Every Mac test suite that opens web pages runs one at a time (issue #51: one missing from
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

# Every action is pinned to a full commit SHA (a tag can be moved to other code).
unpinned=$(grep -hE '^\s*(- )?uses: ' "$root"/.github/workflows/*.yml | grep -vE 'uses: [^@ ]+@[0-9a-f]{40}( |$)' || true)
if [ -z "$unpinned" ]; then ok "every action is pinned to a commit SHA"; else bad "actions not pinned to a commit SHA: $unpinned"; fi

# Every job that releases what servers or the Mac install, deploys, or changes infrastructure runs
# in its approval environment (the owner can require reviewers there): name the workflow, the job
# and the environment.
gate() { # <workflow> <job> <environment>
  if awk -v job="  $2:" -v env="    environment: $3" '
    $0 == job { injob = 1; next }
    injob && /^  [a-z]/ { injob = 0 }
    injob && $0 == env { found = 1 }
    END { exit !found }' "$root/.github/workflows/$1"; then
    ok "$1 job $2 runs in the environment $3"
  else
    bad "$1 job $2 must run in the environment $3"
  fi
}
gate relay-image.yml image production
gate browser-image.yml image production
gate linux-release.yml release release
gate mac-tag.yml tag release
gate mac-tag.yml release release
gate branch-cleanup.yml cleanup branches
# Nothing outside those jobs gets write access to the repository, packages or an identity token.
for f in "$root"/.github/workflows/*.yml; do
  if awk '
    /^  [a-z][a-z0-9_-]*:$/ { env = 0 }
    /^    environment: / { env = 1 }
    /^      (contents|packages|id-token): write/ && !env { bad = 1 }
    END { exit bad }' "$f"; then
    ok "$(basename "$f"): writes and identity tokens only in gated jobs"
  else
    bad "$(basename "$f"): a job without an approval environment asks for write access or an identity token"
  fi
done

# The release jobs read their secrets from Azure Key Vault (keyless, the job's identity token;
# docs/development.md, "Owner setup"), never from GitHub secrets (2026-11-26).
for f in linux-release.yml mac-tag.yml; do
  if grep -qE 'secrets\.' "$root/.github/workflows/$f"; then
    bad "$f reads a GitHub secret; release secrets come from Azure Key Vault"
  elif grep -q 'name: Fetch release secrets from Azure Key Vault' "$root/.github/workflows/$f"; then
    ok "$f fetches its secrets from Azure Key Vault"
  else
    bad "$f has no step that fetches its secrets from Azure Key Vault"
  fi
done

# Validates: FR-1601
# `CI gate` needs every other job of ci.yml and passes only when each passed or was skipped, so a
# failure in any layer CI runs blocks the merge.
ci=$root/.github/workflows/ci.yml
jobs=$(awk '/^jobs:/ { on = 1; next } on && /^  [a-z][a-z0-9_-]*:$/ { sub(/:$/, "", $1); print $1 }' "$ci" | grep -vx gate | sort)
needs=$(awk '$0 == "  gate:" { g = 1 } g && /^    needs: / { sub(/^    needs: \[/, ""); sub(/\]$/, ""); gsub(/, */, "\n"); print; exit }' "$ci" | sort)
if [ -n "$jobs" ] && [ "$jobs" = "$needs" ]; then ok "CI gate needs every job"; else bad "CI gate needs [$needs], the jobs are [$jobs]"; fi
if grep -q "jq -e 'all(.\[\]; .result == \"success\" or .result == \"skipped\")'" "$ci"; then
  ok "CI gate fails when a job it needs didn't pass"
else
  bad "CI gate must fail unless every job it needs passed or was skipped"
fi

# Validates: FR-1502
# The end-to-end checks are reported on a pull request, never required: e2e.yml is its own
# workflow (CI gate can't need it), the Mac's step goes on when it fails, and with nothing
# selected the Linux job passes without running.
e2e=$root/.github/workflows/e2e.yml
if grep -A3 'name: End to end, the Mac app' "$ci" | grep -q 'continue-on-error: true'; then
  ok "the Mac app's end-to-end step is reported, not required"
else
  bad "ci.yml's Mac end-to-end step must have continue-on-error: true"
fi
# With nothing selected, `e2e run` passes without running (relay/cmd/e2e/run_test.go).
grep -q 'make -C relay e2e' "$e2e" && ok "e2e-linux runs make e2e, which passes at once when nothing it covers changed" || bad "e2e.yml must run make -C relay e2e"

# Validates: FR-1503
# The per-pull-request checks run no Claude, use no secret (no Claude subscription), and run on
# GitHub's own runners, never on anyone's Mac.
if grep -qE 'secrets\.|self-hosted' "$e2e"; then bad "e2e.yml uses a secret or a self-hosted runner"; else ok "e2e.yml uses no secret and no self-hosted runner"; fi
if grep -q 'self-hosted' "$ci"; then bad "ci.yml runs on a self-hosted runner"; else ok "ci.yml runs only on GitHub's runners"; fi
if grep -E 'go run \./cmd/e2e|make -C relay e2e' "$e2e" "$ci" | grep -qE -- '-claude|evals'; then
  bad "a per-pull-request check runs Claude"
else
  ok "no per-pull-request check runs Claude"
fi

# Validates: FR-1610
# CI runs each layer with the command a session runs: the fast layer with make test, the
# end-to-end layer with make e2e (spec 016), never its own go run of the checks.
if grep -nE 'go run \./cmd/(e2e|linuxcheck)' "$e2e" "$ci"; then
  bad "a workflow runs the end-to-end checks with go run instead of make -C relay e2e"
else
  ok "no workflow runs the end-to-end checks with go run"
fi
grep -qE '^\s+run: make -C relay e2e BASE="\$BASE"$' "$e2e" && ok "e2e.yml runs make -C relay e2e" || bad "e2e.yml must run: make -C relay e2e BASE=\"\$BASE\""
grep -qE '^\s+run: make -C relay e2e RUNNER=mac BASE="\$BASE" DERIVED_DATA=' "$ci" && ok "ci.yml's Mac job runs make -C relay e2e RUNNER=mac" ||
  bad "ci.yml's Mac end-to-end step must run: make -C relay e2e RUNNER=mac BASE=\"\$BASE\" DERIVED_DATA=..."
[ "$(grep -cE '^\s+run: make test$' "$ci")" -ge 2 ] && ok "ci.yml runs make test for the relay and the Linux program" || bad "ci.yml must run make test for the relay and the Linux program"
grep -q '^e2e:' "$root/relay/Makefile" && ok "relay/Makefile has an e2e target" || bad "relay/Makefile needs an e2e target"

# Validates: FR-1517, FR-1608
# The eval run (real Claude on the test Mac) is started by hand only: no workflow runs it, so it
# never gates a pull request or a release.
if grep -lE 'evals\.sh|cmd/e2e evals|e2e-bin evals|make -C macos evals' "$root"/.github/workflows/*.yml >/dev/null 2>&1; then
  bad "a workflow runs the evals"
else
  ok "no workflow runs the evals"
fi

# Validates: FR-911
# Every relay release is published on ghcr.io as one image for Intel and Arm servers, tagged with
# the commit it was built from (the version it reports) and with latest.
img=$root/.github/workflows/relay-image.yml
relay=$(awk '/- uses: docker\/build-push-action@/ { b = 1; s = "" } b { s = s $0 "\n" } b && /latchkey-relay:latest/ { printf "%s", s; exit }' "$img")
case $relay in
*"platforms: linux/amd64,linux/arm64"*) ok "the relay image is built for Intel and Arm" ;;
*) bad "relay-image.yml's relay build must have platforms: linux/amd64,linux/arm64" ;;
esac
case $relay in
*"push: true"*'ghcr.io/tonimelisma/latchkey-relay:${{ needs.changes.outputs.sha }}'*) ok "the relay image is pushed to ghcr.io with its commit's tag" ;;
*) bad "relay-image.yml's relay build must push ghcr.io/tonimelisma/latchkey-relay tagged with the commit" ;;
esac
case $relay in
*"ghcr.io/tonimelisma/latchkey-relay:latest"*) ok "the relay image is tagged latest" ;;
*) bad "relay-image.yml's relay build must tag ghcr.io/tonimelisma/latchkey-relay:latest" ;;
esac

# Validates: FR-1712
# The browser container's image is checked end to end before it is published, built for Intel and
# Arm, and built again every week for Chromium's security fixes.
bi=$root/.github/workflows/browser-image.yml
if awk '/run: go run .\/cmd\/e2e browser$/ { checked = 1 } /push: true/ && !checked { exit 1 } END { exit !checked }' "$bi"; then
  ok "the browser image is checked before it is published"
else
  bad "browser-image.yml must run e2e browser before it pushes the image"
fi
for want in 'platforms: linux/amd64,linux/arm64' '    - cron: ' 'no-cache: true' 'ghcr.io/tonimelisma/latchkey-browser:latest' 'cosign sign --yes'; do
  if grep -qF -- "$want" "$bi"; then ok "browser-image.yml has $want"; else bad "browser-image.yml lacks $want"; fi
done

# A release workflow's concurrency group holds only runs that may release: GitHub cancels a pending
# run when another joins its group, and no-op runs (CI finishing on a pull request) replaced
# pending releases on 2026-11-28 (run 46214562390), so a merge went unreleased until the next one.
for wf in mac-tag.yml linux-release.yml relay-image.yml browser-image.yml; do
  group=$(awk '/^concurrency:/ { on = 1; next } on && /^[^ #]/ { exit } on' "$root/.github/workflows/$wf")
  case "$group" in
  *"github.event.workflow_run.event == 'push'"*"github.run_id"*) ok "$wf: only a run that may release joins the release group" ;;
  *) bad "$wf: its concurrency group must put runs that can't release (pull-request CI) in a group of their own (github.run_id)" ;;
  esac
done

# Validates: FR-1060
# Every Linux release carries a build provenance attestation for each binary, made by
# linux-release.yml on main before the release is published, and the workflow checks the published
# release against it: each binary's checksum and its attestation's signer workflow and branch.
lr=$root/.github/workflows/linux-release.yml
attest=$(grep -n 'uses: actions/attest-build-provenance@' "$lr" | head -1 | cut -d: -f1)
publish=$(grep -n 'release.sh publish' "$lr" | head -1 | cut -d: -f1)
if [ -n "$attest" ] && [ -n "$publish" ] && [ "$attest" -lt "$publish" ]; then
  ok "linux-release.yml attests the binaries before it publishes them"
else
  bad "linux-release.yml must attest the binaries (actions/attest-build-provenance) before release.sh publish"
fi
if grep -q 'attestations: write' "$lr"; then ok "linux-release.yml may write attestations"; else bad "linux-release.yml's release job needs attestations: write"; fi
verify=$(awk '/name: Verify the published release/ { on = 1 } on' "$lr")
missing=""
for want in 'sha256sum --check' 'gh attestation verify' '--signer-workflow' '.github/workflows/linux-release.yml' '--source-ref refs/heads/main' latchkey-linux-amd64 latchkey-linux-arm64; do
  case $verify in *"$want"*) ;; *) missing="$missing '$want'" ;; esac
done
if [ -z "$missing" ]; then
  ok "linux-release.yml verifies each published binary's checksum and attestation"
else
  bad "linux-release.yml's Verify the published release step lacks:$missing"
fi

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
