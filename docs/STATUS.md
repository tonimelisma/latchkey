# Status

Last updated: 2026-10-20 (tasks.md written)

Xcode signing ready (2026-10-20): the maintainer's Xcode account has a valid "Apple Development" certificate
(team ID `TEAMID1234`, expires 2027-07-22). Keep the team ID out of committed project files
(open source); put it in a gitignored `macos/Local.xcconfig` as `DEVELOPMENT_TEAM`.

## Current phase

Spec 001 is built. Everything that doesn't need the maintainer is done and verified on this Mac
(2026-10-20):

- Relay: all tests pass (`make test`, including a headless-Chrome sign-up → OAuth → pairing →
  battery test), lint clean, container check passes (11 MB image).
- Real Claude Code through a private relay: passes (`make claude-check`).
- Mac app: 32 Swift tests pass (shared fixtures, Secure Enclave key, policies, trace); the real
  connection code passes `make mac-check` (battery matches pmset, a turned-off tool disappears,
  offline noticed in 35 s, reconnect in 0.1 s).

Notes:
- The OAuth server code was written before its contract tests (Constitution VII asks for tests
  first). The tests were then written against the contract and run.
- Not yet run on hardware: the helper (lid-closed keep-awake), because it needs the maintainer's one-time
  approval. Constitution check unchanged.

## Next steps (each needs the maintainer; everything around them is ready)

1. **Approve the helper on this Mac.** Run `make -C macos install` (or let Claude run it), then
   turn on Latchkey in System Settings → General → Login Items. Then Claude runs
   `macos/scripts/helper-check.sh` (keep-awake on, restored after quit and after a crash).
2. **Pick the domain and the public test host** for the hosted relay (open question). Then Claude
   deploys the container (T070) and runs the quickstart steps it can.
3. **Try it from your Claude account and devices** (T072 to T074): add the connector on claude.ai,
   ask from the phone and Desktop. Checklist: `specs/001-core/quickstart.md`. Claude measures the
   hosted tool-call timeout (T073) from the relay's logs during this.
4. **Developer ID, update key, public repository** for signed releases and updates (T082, T083):
   setup steps are at the top of `macos/scripts/release.sh`; then one command publishes.
5. **Uninstall check** (T084) once the app is installed and approved.

## Milestones (from `specs/001-core/plan.md`)

| # | Milestone | State |
|---|---|---|
| M1 | Relay hub + agent protocol, Go test agent | Done |
| M2 | OAuth, passkeys, pairing (relay side) | Done |
| M3 | Mac app: pairs, connects, keeps awake, answers `battery_status` | Done; helper waits for approval |
| M4 | End to end from Claude on phone, web, Desktop | Ready; needs domain, host, the maintainer's devices |
| M5 | Signing, notarization, Sparkle, Docker image | Container done; release needs Developer ID |

## Risks

- Lid-closed keep-awake relies on `pmset disablesleep`, which Apple does not document; reports
  conflict on Apple silicon charger changes. Mitigation: re-apply and read back on every power
  change and wake (plan D7). No spike or hardware test runs (the maintainer, 2026-10-20).

## Open questions

| Question | Resolve by |
|---|---|
| Domain for the hosted relay, and where the public test relay runs | the maintainer, before M4 |
| Claude's hosted-client tool-call timeout (undocumented) | Measure in M4; keep our 60 s cap below it |
| Terms, privacy policy, abuse handling for the hosted relay | Launch blocker, deferred |
| The repository must be public for update downloads (GitHub Releases) | the maintainer, before the first release |
