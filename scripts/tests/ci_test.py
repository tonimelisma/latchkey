#!/usr/bin/env python3
"""Tests for script/ci and the push hook, in a throwaway repository with parts of its own.
Run: scripts/tests/ci_test.py (or `make -C relay script-tests`). Python 3 standard library."""
import datetime
import importlib.machinery
import importlib.util
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

TOP = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def load():
    path = os.path.join(TOP, "script", "ci")
    loader = importlib.machinery.SourceFileLoader("ci", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("ci", loader))
    loader.exec_module(module)
    return module


class Repo(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        self.runs = os.path.join(self.dir, "runs")
        self.repo = os.path.join(self.dir, "repo")
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.com",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.com")
        self.enterContext(mock.patch.dict(os.environ, env, clear=True))
        for folder in ("relay", "macos", "docs"):
            os.makedirs(os.path.join(self.repo, folder))
            self.write(f"{folder}/a", "1")
        self.git("init", "-q", "-b", "main")
        self.commit()
        self.ci = load()
        self.ci.ROOT = self.repo
        self.parts(self.part("relay"), self.part("mac", inputs=["macos"]))

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.repo, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, path, text):
        with open(os.path.join(self.repo, path), "w", encoding="utf-8") as f:
            f.write(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "c", "--allow-empty")

    def part(self, name, command="true", inputs=None, minutes=1, **more):
        return self.ci.Part(name, name, [f"echo {name} >>{self.runs}; {command}"], inputs or [name], minutes, 1, **more)

    def parts(self, *parts):
        self.ci.PARTS = list(parts)

    def run_ci(self, *args):
        """The exit status, and which parts ran."""
        open(self.runs, "w").close()
        self.said = []
        with mock.patch("builtins.print", lambda *a, **_: self.said.append(" ".join(map(str, a)))):
            try:
                code = self.ci.main(list(args))
            except SystemExit as e:
                self.said.append(str(e.code))
                code = 1
        with open(self.runs, encoding="utf-8") as f:
            return code, sorted(f.read().split())


class Records(Repo):
    """Validates: FR-1601, FR-1613"""

    def test_a_commit_that_passed_is_known_and_nothing_runs_twice(self):
        self.assertEqual(self.run_ci("check")[0], 1)
        self.assertEqual(self.run_ci(), (0, ["mac", "relay"]))
        self.assertEqual(self.run_ci("check")[0], 0)
        self.assertEqual(self.run_ci(), (0, []))

    def test_only_the_parts_a_change_touches_run_again(self):
        self.run_ci()
        self.write("relay/a", "2")
        self.commit()
        self.assertEqual(self.run_ci(), (0, ["relay"]))
        self.write("docs/a", "2")
        self.commit()
        self.assertEqual(self.run_ci("check")[0], 0, "no part depends on it")

    def test_a_changed_command_runs_its_own_part_again(self):
        self.run_ci()
        self.parts(self.part("relay", "true; true"), self.part("mac", inputs=["macos"]))
        self.assertEqual(self.run_ci(), (0, ["relay"]))

    def test_worktrees_share_what_passed(self):
        self.run_ci()
        other = os.path.join(self.dir, "other")
        self.git("worktree", "add", "-q", other)
        self.ci.ROOT = other
        self.assertEqual(self.run_ci(), (0, []))

    def test_a_failure_fails_and_is_not_recorded(self):
        self.parts(self.part("relay", "echo the reason; exit 3"), self.part("mac", inputs=["macos"]))
        self.assertEqual(self.run_ci(), (1, ["mac", "relay"]))
        self.assertIn("the reason", "\n".join(self.said))
        self.assertEqual(self.run_ci("check")[0], 1)
        self.assertEqual(self.run_ci()[1], ["relay"], "what passed isn't run again")

    def test_uncommitted_changes_are_refused(self):
        self.write("relay/a", "3")
        self.assertEqual(self.run_ci(), (1, []))

    def test_a_checkout_that_changes_meanwhile_proves_nothing(self):
        self.parts(self.part("relay", f"echo 4 >{self.repo}/relay/a"))
        self.assertEqual(self.run_ci()[0], 1)
        self.git("checkout", "-q", ".")
        self.assertEqual(self.run_ci("check")[0], 1)

    def test_a_part_that_hangs_is_stopped_with_everything_it_started(self):
        self.parts(self.part("relay", f"(sleep 3; echo late >>{self.runs}) & sleep 60", minutes=0.01))
        began = time.monotonic()
        self.assertEqual(self.run_ci()[0], 1)
        self.assertLess(time.monotonic() - began, 20)
        time.sleep(3)
        with open(self.runs, encoding="utf-8") as f:
            self.assertNotIn("late", f.read())

    def test_security_checks_run_again_each_day(self):
        self.parts(self.part("security", inputs=["."], daily=True))
        self.run_ci()
        self.assertEqual(self.run_ci("check")[0], 0)
        tomorrow = datetime.date.today() + datetime.timedelta(days=1)
        with mock.patch.object(self.ci.datetime, "date", mock.Mock(today=lambda: tomorrow)):
            self.assertEqual(self.run_ci("check")[0], 1)

    def test_a_computer_without_a_mac_runs_the_rest_and_says_so(self):
        self.parts(self.part("relay"), self.part("mac", inputs=["macos"], mac=True))
        with mock.patch.object(self.ci, "MAC", False):
            self.assertEqual(self.run_ci(), (0, ["relay"]))
            self.assertEqual(self.run_ci("check", "--here")[0], 0, "it may push")
            self.assertIn("mac", "\n".join(self.said))
            self.assertEqual(self.run_ci("check")[0], 1, "it may not merge")

    def test_a_reported_part_blocks_nothing_and_is_named(self):
        """Validates: FR-1502"""
        self.parts(self.part("relay"), self.part("e2e", "exit 1", inputs=["relay"], required=False))
        self.assertEqual(self.run_ci()[0], 0)
        self.assertIn("e2e failed", "\n".join(self.said))
        self.assertEqual(self.run_ci("check")[0], 0)


class PushHook(Repo):
    """Validates: FR-1601"""

    def setUp(self):
        super().setUp()
        os.makedirs(os.path.join(self.repo, "script"))
        os.makedirs(os.path.join(self.repo, ".githooks"))
        shutil.copy(os.path.join(TOP, ".githooks", "pre-push"), os.path.join(self.repo, ".githooks"))
        # A stand-in that knows which commits passed.
        self.write("script/ci", f'#!/bin/sh\n[ "$1 $2" = "check --here" ] && grep -qx "$3" {self.dir}/passed\n')
        os.chmod(os.path.join(self.repo, "script/ci"), 0o755)
        # A stand-in that finds something private in the commits named.
        self.write("script/private-check", f'#!/bin/sh\n! grep -qx "$1" {self.dir}/private\n')
        os.chmod(os.path.join(self.repo, "script/private-check"), 0o755)
        open(os.path.join(self.dir, "private"), "w").close()
        self.commit()
        self.git("init", "-q", "--bare", os.path.join(self.dir, "remote"))
        self.git("remote", "add", "origin", os.path.join(self.dir, "remote"))
        shutil.copy(os.path.join(TOP, "script", "setup-hooks"), os.path.join(self.repo, "script"))
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.setup_hooks()
        open(os.path.join(self.dir, "passed"), "w").close()

    def setup_hooks(self):
        return subprocess.run([os.path.join(self.repo, "script", "setup-hooks")], capture_output=True).returncode

    def test_a_branch_brings_no_hooks_of_its_own(self):
        """Security review, 2026-12-26: with core.hooksPath in the tree, checking out a stranger's branch ran its hooks."""
        self.git("checkout", "-q", "-b", "stranger")
        for name in ("post-checkout", "pre-push"):
            self.write(f".githooks/{name}", f"#!/bin/sh\ntouch {self.dir}/ran\n")
            os.chmod(os.path.join(self.repo, ".githooks", name), 0o755)
        self.commit()
        self.assertEqual(self.setup_hooks(), 0)
        self.git("checkout", "-q", "main")
        self.git("checkout", "-q", "stranger")
        self.assertFalse(self.push("stranger"))
        self.assertFalse(os.path.exists(os.path.join(self.dir, "ran")))

    def test_someone_elses_hook_is_kept(self):
        hook = os.path.join(self.repo, ".git", "hooks", "pre-push")
        with open(hook, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n# mine\n")
        self.assertNotEqual(self.setup_hooks(), 0)
        with open(hook, encoding="utf-8") as f:
            self.assertIn("mine", f.read())

    def push(self, *args):
        return subprocess.run(["git", "push", "-q", "origin", *args], cwd=self.repo, capture_output=True).returncode == 0

    def test_only_a_commit_that_passed_is_pushed(self):
        self.assertFalse(self.push("main:feat/x"))
        with open(os.path.join(self.dir, "passed"), "w", encoding="utf-8") as f:
            f.write(self.git("rev-parse", "HEAD") + "\n")
        self.assertTrue(self.push("main:feat/x"))
        self.assertTrue(self.push("--delete", "feat/x"), "deleting a branch tests nothing")

    def test_a_commit_with_something_private_is_not_pushed(self):
        for name in ("passed", "private"):
            with open(os.path.join(self.dir, name), "w", encoding="utf-8") as f:
                f.write(self.git("rev-parse", "HEAD") + "\n")
        self.assertFalse(self.push("main:feat/x"))

    def test_a_release_tag_and_an_override_go_through(self):
        self.git("tag", "mac-1.0.0")
        self.assertTrue(self.push("refs/tags/mac-1.0.0"))
        self.assertTrue(self.push("--no-verify", "main:feat/y"))


class RealParts(unittest.TestCase):
    """What the real parts run."""

    def setUp(self):
        self.ci = load()
        self.commands = {p.name: p.commands for p in self.ci.PARTS}

    def test_every_layer_runs_with_the_command_a_session_uses(self):
        """Validates: FR-1601, FR-1610"""
        self.assertIn("make -C relay build lint test", self.commands["relay"])
        self.assertIn("make -C linux lint test", self.commands["linux"])
        self.assertIn("script/with-docker make -C relay e2e BASE={base}", self.commands["e2e"])
        for path, target in (("relay/Makefile", "test e2e lint security script-tests"), ("linux/Makefile", "test lint vuln test-linux")):
            with open(os.path.join(TOP, path), encoding="utf-8") as f:
                text = f.read()
            for t in target.split():
                self.assertRegex(text, rf"(?m)^{t}:", f"{path} {t}")

    def test_what_is_private_is_looked_for(self):
        self.assertEqual(self.commands["private"], ["script/private-check"])

    def test_every_input_exists(self):
        """A path that was renamed would silently stop counting."""
        for part in self.ci.PARTS:
            for path in part.inputs:
                self.assertTrue(os.path.exists(os.path.join(TOP, path)), f"{part.name}: {path}")

    def test_no_check_runs_claude_or_uses_this_mac(self):
        """Validates: FR-1503"""
        everything = " ".join(c for commands in self.commands.values() for c in commands)
        with open(os.path.join(TOP, "script", "release"), encoding="utf-8") as f:
            everything += f.read()
        self.assertIsNone(re.search(r"evals|claude|RUNNER=mac|make -C macos install", everything))

    def test_only_the_end_to_end_checks_are_not_required(self):
        """Validates: FR-1502"""
        self.assertEqual([p.name for p in self.ci.PARTS if not p.required], ["e2e"])

    def test_github_runs_nothing(self):
        self.assertFalse(os.path.exists(os.path.join(TOP, ".github", "workflows")))


class LintersTest(unittest.TestCase):
    def test_the_relays_linter_waits_for_no_other(self):
        """golangci-lint fails while another run on this computer holds its lock, and the parts relay and linux
        run side by side. One of the two leaving the lock alone is enough."""
        lint = subprocess.run(["make", "-n", "-C", os.path.join(TOP, "relay"), "lint"],
                              capture_output=True, text=True, check=True).stdout
        self.assertIn("run --allow-parallel-runners", lint)


class DebianTest(unittest.TestCase):
    def test_the_source_is_sent_to_the_container_not_mounted(self):
        """script/release tests a checkout in the temporary folder, which Colima's machine doesn't see: a mount
        of it is an empty folder there."""
        with open(os.path.join(TOP, "linux", "test", "run-tests.sh"), encoding="utf-8") as f:
            self.assertNotRegex(f.read(), r"-v \"?\$(repo|here)")


if __name__ == "__main__":
    unittest.main()
