# 0263: A check refuses what is private about the developer's Mac

- **Status**: Accepted
- **Date**: 2026-12-27
- **Builds on**: [0256](0256-checks-and-releases-run-on-the-developers-mac.md)

## Context

The repository is public. The privacy review of each commit (CLAUDE.md) is a person or an AI reading a diff,
and one missed line stays in Git's history. A list of what to look for can't be in the repository, since the list
itself would be private.

## Decision

`script/private-check` reads the values when it runs: this Mac's names, home folder, serial number, hardware
model, hardware ID, temporary folder and network addresses, the addresses it is signed in with, the deployment's own
settings, and one value per line from `.private-values`, which is gitignored. It looks for them in every file of the
commit, and in the files, messages and authors of every commit that isn't on main yet, since a push publishes those too. `script/ci` runs it as the part `private`, and the push hook
runs it on each commit pushed. It names the kind of value and the place, never the value.

Releases are built in a folder under `/tmp`, not in the user's own temporary folder: compiled code keeps the path it
was built in. `macos/scripts/publish.sh` refuses a disk image that holds the home or the temporary folder's path.

## Consequences

- **Good**: a known private value can't be pushed by mistake, and none of them is written down in the repository.
- **Bad**: it only knows values, not meaning: a company the maintainer uses or a count of their messages still needs
  the privacy review.
- **Failure modes**: on a computer without these values (a cloud session) it has little to look for and says so; the
  Mac that merges checks again.

## Alternatives

- **A list of private terms in the repository**, plain or hashed: a hash of a short name is easily guessed.
- **Only gitleaks**: it finds keys and tokens, not names, addresses or a home folder.
