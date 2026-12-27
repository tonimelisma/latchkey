# 0262. The relay leaves out a tool that breaks a rule, and keeps the machine

- Status: accepted
- Date: 2026-12-26
- Deciders: maintainer

## Context and problem

The relay holds every tool a machine offers to the protocol's rules: names, schemas, and the input properties
that are the relay's own. One tool that broke a rule closed the connection (4005), and the machine tried again
with the same list for as long as it ran. On 2026-12-26 a new Mac tool defined the relay's `caller`: everyone who
turned that tool on lost the whole Mac, and only an update of the app could bring it back.

## Decision

- The relay leaves out each tool that breaks a rule and keeps the others and the connection ("Leave out the
  tool", 2026-12-26). Of two tools with one name the first stays.
- Its log names the tools it left out and why, in one line for each list, cut to a fixed length. The line names the
  account, so a problem report carries it.
- A message that can't be read, a list over the limits (256 tools, 512 KiB), and anything but the file tools in
  `file_tools` still close the connection: there is no sound list to keep.
- The rules are in one function, `agentproto.SoundTools`, used as a list arrives and as a stored one is read.

## Consequences

- Good: a mistake in one tool costs that tool. A relay that learns a new rule doesn't take older machines
  offline.
- Good: nothing that breaks a rule reaches the AI or the MCP SDK, as before.
- Bad: the mistake is quieter. The app's tests hold every tool it can offer to the same rules, with fixtures both
  sides read, so a broken tool fails a check before a release.

## Alternatives considered

- Closing the connection, as before: loud, but it takes away every tool for the fault of one, and trying again
  can't help.
- The machine checking its own list before it sends it: it only knows the rules it was released with, and those
  were what was out of date.
- Correcting the tool (taking out the property): the relay would guess what the tool meant, and the tool would
  then miss an argument it asks for.
