#!/usr/bin/env python3
"""Tests for script/pr-check, with made-up descriptions of this repository's own commit.
Run: scripts/tests/pr_check_test.py (or `make -C relay script-tests`). Python 3 standard library.
Validates: FR-1601"""
import os
import re
import subprocess
import tempfile
import unittest

TOP = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def description(first=""):
    """What the template asks for, filled in, after `first`."""
    with open(os.path.join(TOP, ".github", "pull_request_template.md"), encoding="utf-8") as f:
        headings = re.findall(r"^## .+$", f.read(), re.M)
    return first + "\n\n" + "\n\n".join(f"{h}\n\nWords." for h in headings)


def check(body):
    with tempfile.NamedTemporaryFile("w", suffix=".md", encoding="utf-8") as f:
        f.write(body)
        f.flush()
        return subprocess.run([os.path.join(TOP, "script", "pr-check"), "--title", "docs: t", "--body-file", f.name,
                               "--base", "HEAD", "--head", "HEAD"], cwd=TOP, capture_output=True, text=True)


class PrCheck(unittest.TestCase):
    def test_a_description_that_names_nobody_passes(self):
        for first in ("", '<!-- claude-projects-attribution: {"github_login":"zedq"} -->',
                      "The check was requested by a reviewer."):
            with self.subTest(first):
                done = check(description(first))
                self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_a_line_that_says_who_asked_is_refused(self):
        for line in ("_Requested by **Zed** · [project thread](https://example.com/t)_", "Requested by Zed",
                     "> *requested by Zed Quill*"):
            with self.subTest(line):
                done = check(description(line))
                self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
                self.assertIn("who asked for the change", done.stdout)
                self.assertNotIn("Zed", done.stdout)


if __name__ == "__main__":
    unittest.main()
