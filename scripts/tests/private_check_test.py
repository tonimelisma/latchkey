#!/usr/bin/env python3
"""Tests for script/private-check, in throwaway repositories with made-up values.
Run: scripts/tests/private_check_test.py (or `make -C relay script-tests`). Python 3 standard library."""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

TOP = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
# Made up; nobody's.
MADE_UP = [("this Mac's name", "Zed's Quiet Laptop"), ("this Mac's home folder", "/Users/zedq"),
           ("this Mac's serial number", "ZQ9XX7TEST"), ("this Mac's hardware model", "Mac99,42"),
           ("a network address of this Mac", "10.77.66.55")]


def load():
    path = os.path.join(TOP, "script", "private-check")
    loader = importlib.machinery.SourceFileLoader("private_check", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("private_check", loader))
    loader.exec_module(module)
    return module


class PrivateCheck(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@users.noreply.github.com",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@users.noreply.github.com")
        self.enterContext(mock.patch.dict(os.environ, env, clear=True))
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "zed@private.example")
        self.write(".gitignore", ".private-values\n.env\nmacos/Config/Local.xcconfig\n")
        self.write("a.txt", "nothing here\n")
        self.commit("start")
        self.check = load()
        self.check.ROOT = self.dir
        self.enterContext(mock.patch.object(self.check, "mac_values", lambda: list(MADE_UP)))

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.dir, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, path, text):
        full = os.path.join(self.dir, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode())

    def commit(self, message="c"):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def run_check(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = self.check.main(list(args))
        return code, out.getvalue()

    def refused(self, value, where):
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn(where, out)
        self.assertNotIn(value.lower(), out.lower(), "the value itself is never printed")
        return out

    def test_a_clean_commit_passes(self):
        self.assertEqual(self.run_check()[0], 0)

    def test_each_of_the_macs_values_is_refused_by_kind_and_place(self):
        for kind, value in MADE_UP:
            with self.subTest(kind):
                self.write("a.txt", f"one\nsaid {value.upper()}, there\n")
                self.commit()
                self.assertIn(kind, self.refused(value, "a.txt:2"))

    def test_a_value_in_a_binary_file_or_a_path_is_refused(self):
        self.write("a.bin", b"\x00\xff/Users/zedq/x\x00")
        self.commit()
        self.refused("/Users/zedq", "a.bin")
        self.git("rm", "-q", "a.bin")
        self.write("notes/zq9xx7test.md", "x")
        self.commit()
        self.assertIn("a file's name", self.refused("ZQ9XX7TEST", "serial number"))

    def test_the_configured_address_and_the_gitignored_file_are_checked(self):
        self.write("a.txt", "write to zed@private.example\n")
        self.commit()
        self.refused("zed@private.example", "a.txt:1")
        self.write("a.txt", "the Hidden Project\n")
        self.write(".private-values", "# comment\n\nhidden project\n")
        self.commit()
        self.refused("hidden project", "a.txt:1")

    def test_the_deployments_own_settings_are_checked(self):
        self.write(".env", "DEPLOY_HOST=relay.zed.example\nOTHER=nothing\n")
        self.write("macos/Config/Local.xcconfig", "DEVELOPMENT_TEAM = ZEDTEAM123\n")
        self.write("a.txt", "relay.zed.example\nzedteam123\nnothing\n")
        self.commit()
        out = self.refused("relay.zed.example", "a.txt:1")
        self.assertIn("a.txt:2", out)
        self.assertNotIn("a.txt:3", out)

    def test_messages_and_authors_of_the_new_commits_are_checked(self):
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.write("a.txt", "fine\n")
        self.commit("seen on Zed's Quiet Laptop")
        self.refused("Zed's Quiet Laptop", "message")
        self.git("commit", "-q", "--amend", "-m", "fine", "--author", "Zed <zed@private.example>")
        self.refused("zed@private.example", "author")

    def test_a_value_added_and_taken_out_again_is_still_pushed_and_so_refused(self):
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.write("a.txt", "serial ZQ9XX7TEST\n")
        self.commit()
        self.write("a.txt", "nothing\n")
        self.commit()
        out = self.refused("ZQ9XX7TEST", "an earlier commit")
        self.assertIn("serial number", out)

    def test_a_file_name_only_an_earlier_commit_had_is_refused(self):
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("mv", "a.txt", "zq9xx7test.txt")
        self.commit()
        self.git("mv", "zq9xx7test.txt", "a.txt")
        self.commit()
        self.refused("ZQ9XX7TEST", "an earlier commit")

    def test_what_a_merged_branch_added_and_took_out_is_refused(self):
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("checkout", "-q", "-b", "side")
        self.write("b.txt", "serial ZQ9XX7TEST\n")
        self.commit()
        self.write("b.txt", "nothing\n")
        self.commit()
        self.git("checkout", "-q", "main")
        self.write("c.txt", "c\n")
        self.commit()
        self.git("merge", "-q", "--no-ff", "-m", "merge", "side")
        self.refused("ZQ9XX7TEST", "an earlier commit")

    def test_a_folder_inside_a_longer_path_is_refused(self):
        with mock.patch.object(self.check, "mac_values", lambda: [("this Mac's temporary folder", "/var/folders/zq/zq77")]):
            self.write("a.txt", "/private/var/folders/zq/zq77/T/x\n")
            self.commit()
            self.refused("/var/folders/zq/zq77", "a.txt:1")

    def test_a_letter_of_another_alphabet_beside_it_hides_nothing(self):
        self.write("a.bin", b"\xc3\xa9ZQ9XX7TEST\xc3\xa9")
        self.commit()
        self.refused("ZQ9XX7TEST", "a.bin")

    def test_letters_beyond_ascii_match_in_any_case_and_spelling(self):
        with mock.patch.object(self.check, "mac_values", lambda: [("this Mac's name", "Zoë\u2019s Öljy")]):
            for said in ("ZOË'S ÖLJY", "zoe\u0308\u2019s o\u0308ljy"):
                with self.subTest(said):
                    self.write("a.txt", f"on {said}, today\n")
                    self.commit()
                    self.refused(said, "a.txt:1")

    def test_part_of_a_longer_word_is_no_match(self):
        self.write("a.txt", "xZQ9XX7TESTx 110.77.66.55 10.77.66.551 Mac99,421\n")
        self.commit()
        self.assertEqual(self.run_check()[0], 0)

    def test_public_and_generic_values_are_not_private(self):
        values = [("this Mac's name", "MacBook Pro"), ("this Mac's user name", "tonimelisma"),
                  ("a network address of this Mac", "192.168.1.9"), ("an address of yours", "1+me@users.noreply.github.com")]
        with mock.patch.object(self.check, "mac_values", lambda: values):
            self.write("a.txt", "Sam's MacBook Pro\ngithub.com/tonimelisma/latchkey\n192.168.1.9\n1+me@users.noreply.github.com\n")
            self.commit()
            self.assertEqual(self.run_check()[0], 0)

    def test_it_reads_a_named_commit_not_the_folder(self):
        self.write("a.txt", "/Users/zedq\n")
        self.commit()
        self.assertEqual(self.run_check("HEAD^")[0], 0)
        self.assertEqual(self.run_check("HEAD")[0], 1)


if __name__ == "__main__":
    unittest.main()
