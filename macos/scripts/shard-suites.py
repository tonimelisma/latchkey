#!/usr/bin/env python3
"""Splits the tests that run one at a time (page-suites.txt, timing-suites.txt) into groups of about
equal time, one for each of ci.sh's side-by-side test programs.

    shard-suites.py <groups> <group index>   the group's suites, one per line
    shard-suites.py quiet                    the suites of quiet-suites.txt: tests of short time limits, which
                                             run with nothing beside them (a 0.5 s limit measured 0.514 s
                                             beside another test program); no group has them
    shard-suites.py measured <results>       rewrites suite-seconds.txt from a run's result bundles
                                             (build/ci/results), so that the groups stay equal
    shard-suites.py check                    checks the lists, prints each problem and exits 1

The check (a suite that opened pages ran side by side with the unit tests and failed at
random for three rounds): every suite whose own declaration makes a LockedBrowser or opens a page in
one (`.open(html:`, `.open("http`) is in page-suites.txt or timing-suites.txt; every listed suite
exists; and suite-seconds.txt has a line for each listed suite and no other. A suite that opens pages
only through another file's helper isn't seen: list it by hand.

Times come from suite-seconds.txt ("seconds suite" per line); a suite not listed counts 20 s. Largest
first into the emptiest group, always the same answer for the same files, so all groups agree.
"""
import json
import pathlib
import re
import subprocess
import sys

# Suites longer than a group's share, split by test (each test an equal part of the suite's
# time): the suite's file holds only that suite, so its tests are its file's @Test functions.
split = {"SignInFillTests": "SignInFillTests.swift"}

here = pathlib.Path(__file__).parent
quiet = [l.strip() for l in (here / "quiet-suites.txt").read_text().split("\n") if l.strip()]
if sys.argv[1] == "quiet":
    print("\n".join(quiet))
    sys.exit(0)


def listed(name):
    return [l.strip() for l in (here / name).read_text().split("\n") if l.strip()]


if sys.argv[1] == "check":
    # Top-level declarations start in column 0 (swift format); each runs to the next one.
    decl = re.compile(
        r"^(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:(?:final|private|fileprivate|nonisolated)\s+)*"
        r"(struct|class|enum|actor|extension|func)\s+([\w.]+)"
    )
    opens = re.compile(r"\bLockedBrowser\(|\.open\((?:html:|\"https?:)")
    suites, pages = set(), {}
    for f in sorted((here.parent / "Tests").glob("*.swift")):
        current = None
        for line in f.read_text().split("\n"):
            m = decl.match(line) if line[:1] not in (" ", "\t", "}", "/", "") else None
            if m:
                current = m.group(2) if m.group(1) in ("struct", "class", "enum", "actor") else None
            if current is None:
                continue
            if re.search(r"@Test\b", line):
                suites.add(current)
            if opens.search(line):
                pages.setdefault(current, f.name)
    one_at_a_time = set(listed("page-suites.txt")) | set(listed("timing-suites.txt"))
    timed = {l.split()[1].split("/")[0] for l in listed("suite-seconds.txt") if len(l.split()) == 2}
    problems = [
        f"{s} ({pages[s]}) opens pages but isn't in page-suites.txt: it would run side by side with the unit tests"
        for s in sorted(suites & set(pages) - one_at_a_time)
    ]
    problems += [f"{s} is listed but no suite has that name" for s in sorted(one_at_a_time - suites)]
    problems += [f"{s} is listed but has no line in suite-seconds.txt" for s in sorted(one_at_a_time - timed)]
    problems += [f"suite-seconds.txt has {s}, which isn't listed" for s in sorted(timed - one_at_a_time)]
    print("\n".join(problems) or f"ok: {len(one_at_a_time)} suites listed, {len(suites & set(pages))} seen opening pages")
    sys.exit(1 if problems else 0)
if sys.argv[1] == "measured":
    took = {s: 0.0 for s in listed("page-suites.txt") + listed("timing-suites.txt")}

    def add(node):
        suite = (node.get("nodeIdentifier") or "").split("/")[0]
        if node.get("nodeType") == "Test Case" and suite in took:
            took[suite] += node.get("durationInSeconds") or 0
        for child in node.get("children", []):
            add(child)

    for bundle in pathlib.Path(sys.argv[2]).glob("*.xcresult"):
        read = ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle)]
        for node in json.loads(subprocess.run(read, capture_output=True, check=True).stdout)["testNodes"]:
            add(node)
    lines = [f"{max(1, round(t))} {s}" for s, t in sorted(took.items(), key=lambda x: (-round(x[1]), x[0]))]
    (here / "suite-seconds.txt").write_text("\n".join(lines) + "\n")
    sys.exit(0)
jobs, index = int(sys.argv[1]), int(sys.argv[2])
suites = []
for name in ("page-suites.txt", "timing-suites.txt"):
    for line in (here / name).read_text().split("\n"):
        if line.strip() and line.strip() not in suites and line.strip() not in quiet:
            suites.append(line.strip())
seconds = {}
known = here / "suite-seconds.txt"
if known.exists():
    for line in known.read_text().split("\n"):
        parts = line.split()
        if len(parts) == 2:
            seconds[parts[1]] = float(parts[0])
units = []
for s in suites:
    if s in split:
        text = (here.parent / "Tests" / split[s]).read_text()
        names = re.findall(r"@Test(?:\([^)]*\))?\s+func\s+(\w+)\(\)", text)
        for n in names:
            units.append(f"{s}/{n}()")
            seconds[f"{s}/{n}()"] = seconds.get(s, 20.0) / len(names)
    else:
        units.append(s)
suites = units
load = [0.0] * jobs
given = [[] for _ in range(jobs)]
for s in sorted(suites, key=lambda s: (-seconds.get(s, 20.0), s)):
    j = min(range(jobs), key=lambda j: (load[j], j))
    load[j] += seconds.get(s, 20.0)
    given[j].append(s)
print("\n".join(given[index]))
print(f"shard {index}: about {load[index]:.0f} s of tests", file=sys.stderr)
