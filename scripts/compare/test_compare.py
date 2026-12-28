#!/usr/bin/env python3
"""Tests everything in compare.py that needs no window. Run it directly; it opens no editor. Building the driver's tests takes a few seconds."""
import argparse
import contextlib
import io
import json
import math
import os
import random
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare as c


class Folder(unittest.TestCase):
    def setUp(self):
        self.work = Path(tempfile.mkdtemp(prefix="compare-test-")).resolve()
        self.addCleanup(shutil.rmtree, self.work, True)


class Statistics(unittest.TestCase):
    def test_interval_needs_six_values(self):
        self.assertIsNone(c.interval([1, 2, 3, 4, 5]))
        self.assertEqual(c.interval([3, 1, 2, 6, 5, 4]), (1, 6))
        self.assertEqual(c.interval(list(range(1, 13))), (3, 10))  # the textbook ranks for n = 12

    def test_interval_covers_the_true_median(self):
        rng = random.Random(7)
        for n in (6, 12, 25):
            hits = 0
            for _ in range(2000):  # skewed like launch times; the median of this distribution is ln 2
                low, high = c.interval([rng.expovariate(1) for _ in range(n)])
                hits += low <= math.log(2) <= high
            self.assertGreaterEqual(hits / 2000, 0.94, n)

    def test_verdicts(self):
        ours = [10, 11, 12, 13, 14, 15]
        self.assertEqual(c.verdict([20, 21, 22, 23, 24, 25], ours), "worse")
        self.assertEqual(c.verdict([1, 2, 3, 4, 5, 6], ours), "better")
        self.assertEqual(c.verdict([15, 21, 22, 23, 24, 25], ours), "tie")
        self.assertEqual(c.verdict([1, 2], ours), "")

    def test_a_missing_time_counts_as_slow(self):
        self.assertEqual(c.median([1, None, None]), math.inf)
        self.assertEqual(c.median([1, 2, None]), 2)
        self.assertEqual(c.verdict([None] * 6, [1, 2, 3, 4, 5, 6]), "worse")
        self.assertEqual(c.verdict([None] * 6, [None] * 6), "tie")
        self.assertEqual(c.quantile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9), 9)


class Order(unittest.TestCase):
    def test_order_depends_only_on_the_seed(self):
        make = lambda seed: c.schedule(["a", "b", "c"], [1, 2], ["launch", "type"], 4, 2, seed)
        self.assertEqual(make(5), make(5))
        self.assertNotEqual(make(5), make(6))

    def test_every_round_holds_each_combination_once(self):
        jobs = c.schedule(["a", "b", "c"], [1, 2], ["launch", "type"], 4, 2, 5)
        rounds = [[(j["editor"], j["size"], j["measure"]) for j in jobs if j["round"] == r] for r in (1, 2, 3, 4)]
        self.assertEqual([len(r) for r in rounds], [12, 12, 6, 6])
        self.assertTrue(all(len(set(r)) == len(r) for r in rounds))
        self.assertEqual([j["round"] for j in jobs], sorted(j["round"] for j in jobs))


class Arguments(unittest.TestCase):
    def rejects(self, *arguments):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stop:
            c.parse(arguments)
        self.assertEqual(stop.exception.code, 2)

    def test_defaults_quick_and_choices(self):
        o = c.parse([])
        self.assertEqual((o.editors, o.sizes, o.rounds, o.sessions), (list(c.EDITORS), [20_000, 1_000_000], 12, 6))
        o = c.parse(["--quick", "--rounds", "3"])
        self.assertEqual((o.sizes, o.rounds, o.sessions), ([20_000], 3, 1))
        o = c.parse(["--sizes", "10MB,20kb,10MB", "--editors", "zed,ours", "--measure", "cold", "--seed", "0"])
        self.assertEqual((o.sizes, o.editors, o.measure, o.seed), ([10_000_000, 20_000], ["zed", "ours"], ["cold"], 0))

    def test_bad_values(self):
        for bad in (["--sizes", "big"], ["--sizes", "0KB"], ["--sizes", ""], ["--editors", "emacs"], ["--measure", "fun"],
                    ["--rounds", "0"], ["--keys", "-1"], ["extra"]):
            self.rejects(*bad)

    def test_sizes(self):
        self.assertEqual(c.parse_size("20KB"), 20_000)
        self.assertRaises(argparse.ArgumentTypeError, c.parse_size, "-1MB")
        self.assertEqual([c.label(s) for s in (20_000, 1_000_000, 10_000_000)], ["20KB", "1MB", "10MB"])


class Documents(unittest.TestCase):
    def test_same_every_time_and_close_to_the_size(self):
        small, big = c.document(20_000), c.document(1_000_000)
        self.assertEqual(small, c.document(20_000))
        self.assertTrue(big.startswith(small[:20_000]))
        for text, size in ((small, 20_000), (big, 1_000_000)):
            self.assertTrue(size <= len(text.encode()) < size + 1000)


class Profiles(Folder):
    def database(self, path, statements):
        path.parent.mkdir(parents=True, exist_ok=True)
        with contextlib.closing(sqlite3.connect(str(path))) as db:
            for s in statements:
                db.execute(*s) if isinstance(s, tuple) else db.execute(s)
            db.commit()

    def test_everything_stays_in_the_work_folder(self):
        for kind in c.EDITORS.values():
            e = kind(self.work)
            c.seed(e)
            e.doc.write_text("x")
            for path in [e.doc, e.state, e.template]:
                self.assertIn(self.work, path.parents)
            for priming in (True, False):
                for part in e.command(priming)[1:]:
                    self.assertNotIn(str(Path.home() / "Library"), part)
            self.assertEqual(e.copied, self.work in e.program_app.parents)
            if not e.copied:
                self.assertIn(str(e.state / "user"), " ".join(e.command()))

    def test_vscode_never_uses_its_folders_in_your_home(self):
        e = c.VSCode(self.work)
        for name in ("user-data", "extensions", "shared-data", "agent-plugins"):  # or it uses ~/.vscode and ~/.vscode-shared
            self.assertIn(f"--{name}-dir={e.state / name}", e.command())
        self.assertIn(f"VSCODE_PORTABLE={e.state}", c.options_for(e))  # nothing else moves ~/.vscode/argv.json
        c.seed(e)
        self.assertTrue((e.state / "argv.json").exists())

    def test_first_open_rule_is_the_same_for_every_editor(self):
        for kind in c.EDITORS.values():
            with mock.patch.object(kind, "app", self.work), mock.patch.object(c, "awaits_first_open", lambda app: True):
                self.assertIn("open it once yourself", kind(self.work).problem())

    def test_seeded_files_are_valid_json(self):
        for kind in (c.Zed, c.VSCode, c.Obsidian):
            e = kind(self.work)
            c.seed(e)
            files = list(e.state.rglob("*.json"))
            self.assertGreaterEqual(len(files), 2)
            for f in files:
                json.loads(f.read_text())
        vault = json.loads((e.state / "user/obsidian.json").read_text())["vaults"]
        self.assertEqual([v["path"] for v in vault.values()], [str(e.doc.parent)])

    def test_marktext_keeps_to_its_own_folder(self):
        e = c.MarkText(self.work)
        c.seed(e)
        self.assertFalse(json.loads((e.state / "user/preferences.json").read_text())["restoreEditors"])
        self.assertIn(f"--user-data-dir={e.state / 'user'}", e.command())

    def test_every_editor_may_be_a_download_that_is_not_installed(self):
        with mock.patch.object(c, "ROOT", self.work), mock.patch.object(c.Obsidian, "app", "/Applications/Not Installed.app"):
            self.assertEqual(c.Obsidian(self.work).source, self.work / "build/compare/apps/Not Installed.app")

    def test_each_run_starts_from_the_template(self):
        e = c.Zed(self.work)
        c.seed(e)
        (e.state / "user/SingletonLock").symlink_to("host-123")
        c.keep_as_template(e)
        c.reset(e, "one")
        (e.state / "user/left-over").write_text("x")
        c.reset(e, "two")
        self.assertEqual(e.doc.read_text(), "two")
        self.assertFalse((e.state / "user/left-over").exists())
        self.assertFalse((e.state / "user/SingletonLock").is_symlink())
        self.assertTrue((e.state / "user/config/settings.json").exists())

    def test_zed_check(self):
        e = c.Zed(self.work)
        c.seed(e)
        self.assertIsNotNone(e.check())
        db = e.state / "user/db/0-stable/db.sqlite"
        self.database(db, ["CREATE TABLE items (workspace_id, pane_id, kind)", "INSERT INTO items VALUES (1, 1, 'Editor')"])
        self.assertIsNotNone(e.check())
        self.database(db, ["INSERT INTO items VALUES (1, 2, 'MarkdownPreviewView')"])
        self.assertIsNone(e.check())

    def test_vscode_check(self):
        e = c.VSCode(self.work)
        c.seed(e)
        self.assertIsNotNone(e.check())
        rows = {"memento/workbench.parts.editor": "files.fileEditorInput markdown.preview", "workbench.sideBar.hidden": "true",
                "workbench.auxiliaryBar.hidden": "false", "workbench.panel.hidden": "true"}
        db = e.state / "user-data/User/workspaceStorage/1/state.vscdb"
        self.database(db, ["CREATE TABLE ItemTable (key, value)"] + [("INSERT INTO ItemTable VALUES (?, ?)", r) for r in rows.items()])
        self.assertIn("auxiliaryBar", e.check())
        self.database(db, ["UPDATE ItemTable SET value = 'true' WHERE key LIKE '%hidden'"])
        self.assertIsNone(e.check())

    def test_obsidian_check(self):
        e = c.Obsidian(self.work)
        c.seed(e)
        self.assertIsNone(e.check())
        c.write_json(e.state / "vault/.obsidian/workspace.json", {"main": {}})
        self.assertIsNotNone(e.check())

    def test_clean_up_removes_only_the_copies(self):
        library, work, user = self.work / "Library", self.work / "run", self.work / "folders"
        mine = [library / "Preferences/local.compare.ours.plist", library / "Caches/local.compare.textedit/x", work / "ours/state/doc.md",
                user / "T/local.compare.textedit.savedState/window_1.data", user / "C/com.apple.WebKit.GPU+local.compare.ours/x"]
        others = [library / "Preferences/local.sting.plist", library / "Caches/abnerworks.Typora/x", user / "C/local.sting/x"]
        for f in mine + others:
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text("x")
        locked = library / "Autosave Information/local.compare.ours.plist"  # one that cannot be removed must not stop the rest
        locked.parent.mkdir()
        locked.write_text("x")
        locked.parent.chmod(0o500)
        self.addCleanup(locked.parent.chmod, 0o700)
        c.clean_up(work, library, user)
        self.assertEqual([f.exists() for f in mine + others], [False] * 5 + [True] * 3)


class FakeDriver:
    """Stands in for the real driver: answers from a list of statuses, then always "ok"."""

    def __init__(self, statuses=(), after=0):
        self.statuses, self.after, self.calls = list(statuses), after, []

    def run(self, mode, *arguments):
        self.calls.append((mode, arguments))
        if mode == "evict":
            return {"status": "ok", "pages": 1000, "after": self.after}
        status = self.statuses.pop(0) if self.statuses else "ok"
        if status != "ok":
            return {"status": status, "reason": "the user pressed a key"}
        if mode == "type":
            return {"status": "ok", "missing": [], "source": [9, 10, None], "preview": [] if "--single" in arguments else [14, 15, 16]}
        return {"status": "ok", "missing": [] if "--single" in arguments else ["preview"], "window": 200, "source": 210, "preview": None, "memory": [{"name": "app", "mb": 50.0}, {"name": "helper", "mb": 20.0}, {"name": "helper", "mb": 5.0}]}


class Running(Folder):
    def go(self, driver, measures="launch,type", rounds=1, sessions=1):
        o = c.parse(["--sizes", "20KB", "--measure", measures, "--rounds", str(rounds), "--sessions", str(sessions), "--seed", "3"])
        editors = {k: c.EDITORS[k](self.work) for k in ("ours", "textedit")}
        for e in editors.values():
            c.seed(e)
            c.keep_as_template(e)
        records = [{"kind": "meta", "date": "today", "seed": 3, "macos": "27", "machine": "Mac", "power": "mains power", "left_out": {"Zed": "not installed"},
                    "watch": {"20000": 12}, "editors": {k: {"name": e.name, "version": "1", "single": e.single} for k, e in editors.items()}}]
        jobs = c.schedule(editors, o.sizes, o.measure, o.rounds, o.sessions, o.seed)
        with contextlib.redirect_stdout(io.StringIO()):
            c.run_all(driver, editors, jobs, o, records.append, self.work)
        return [json.loads(json.dumps(r)) for r in records]  # as if read back from results.jsonl

    def test_interrupted_run_gets_one_more_chance(self):
        records = self.go(FakeDriver(["aborted"]))
        runs = [r for r in records if r["kind"] == "run"]
        self.assertEqual([r["status"] for r in runs], ["aborted", "ok", "ok", "ok", "ok"])
        self.assertTrue(runs[-1]["again"])
        self.assertIn("aborted, the user pressed a key (1x)", c.summarize(records))

    def test_three_interruptions_in_a_row_stop_everything(self):
        records = self.go(FakeDriver(["skipped", "aborted", "skipped"]), rounds=5)
        self.assertEqual([r["kind"] for r in records], ["meta", "run", "run", "run", "stopped"])
        self.assertIn("Stopped early", c.summarize(records))

    def test_cold_launch_evicts_first_and_refuses_if_that_fails(self):
        driver = FakeDriver()
        self.go(driver, "cold")
        self.assertEqual([m for m, _ in driver.calls], ["evict", "launch"] * 2)
        driver = FakeDriver(after=11)
        records = self.go(driver, "cold")
        self.assertEqual({m for m, _ in driver.calls}, {"evict"})
        self.assertEqual({r["status"] for r in records if r["kind"] == "run"}, {"failed"})

    def test_memory_counts_only_with_the_document_on_screen(self):
        memory = [{"name": "A", "mb": 100}, {"name": "B", "mb": 20}]
        self.assertEqual(c.total({"memory": memory, "missing": []}), 120)
        self.assertIsNone(c.total({"memory": memory, "missing": ["source"]}))

    def test_summary(self):
        text = c.summarize(self.go(FakeDriver(), "launch,cold,type", rounds=6, sessions=6))
        self.assertIn("| Sting | 200 ms (200–200) | 210 ms (210–210) | over the limit (over the limit–over the limit) | 75 MB (75–75) | 6 |", text)
        self.assertIn("| TextEdit | 200 ms (200–200) tie | 210 ms (210–210) tie | none | 75 MB (75–75) tie | 6 |", text)
        self.assertIn("- TextEdit: app 50, helper 25", text)
        self.assertIn("own files not cached", text)
        self.assertIn("| TextEdit | 10 ms (10–10) tie | none | over the limit (over the limit–over the limit) tie | none | 6 |", text)
        self.assertIn("- Zed: not measured, not installed", text)

        self.assertIn("- Sting, 20KB launch: over the limit, because its preview did not show the document in time; look at the picture (6x)", text)
        self.assertNotIn("TextEdit, 20KB launch: over", text)

    def test_slow_sessions_count_as_slow(self):
        def summary(slow):
            records = self.go(FakeDriver(), "type", sessions=12)
            for r in records[1:]:
                r["source"] = [100] * 20 if r["editor"] == "ours" else [None] * 20 if r["round"] <= slow else [50] * 20
            return c.summarize(records)

        self.assertIn("| TextEdit | 50 ms (50–50) better |", summary(0))
        self.assertIn("| TextEdit | over the limit (50–over the limit) tie |", summary(6))
        self.assertIn("| TextEdit | over the limit (over the limit–over the limit) worse |", summary(12))

    def test_every_time_over_the_limit_is_explained(self):
        records = self.go(FakeDriver(), "launch,type")
        for r in records[1:]:
            r.update(missing=[], **({"source": [9, None], "preview": [None, None]} if r["measure"] == "type" else {"source": None}))
            if r["editor"] == "textedit" and r["measure"] == "type":
                r.update(missing=["source"], source=[None, None], reason="no window appeared")
        problems = c.summarize(records).split("## Problems")[1]
        for line in ("Sting, 20KB type: over the limit, because a key did not show in its source in time, or that kept changing (1x)",
                     "Sting, 20KB type: over the limit, because a key did not show in its preview in time, or that kept changing (1x)",
                     "Sting, 20KB launch: over the limit, because its preview was still changing at the end (1x)",
                     "TextEdit, 20KB type: over the limit, because no window appeared (1x)",
                     "TextEdit, 20KB launch: over the limit, because its source was still changing at the end (1x)"):
            self.assertIn(line, problems)
        self.assertNotIn("TextEdit, 20KB launch: over the limit, because its preview", problems)

    def test_few_runs_get_no_verdict(self):
        self.assertNotIn(" tie", c.summarize(self.go(FakeDriver(), rounds=2)).split("## 20KB", 1)[1])


class DriverProcess(Folder):
    def test_control_c_waits_until_the_driver_has_cleaned_up(self):
        driver = self.work / "driver"  # needs a second to quit its editor, like the real one
        driver.write_text(f"#!/bin/bash\ntrap 'sleep 1; touch {self.work}/cleaned; exit' TERM\ntouch {self.work}/started\nwhile :; do sleep 0.05; done\n")
        driver.chmod(0o755)
        code = f"""import signal, sys; sys.path.insert(0, {str(c.HERE)!r}); sys.dont_write_bytecode = True; import compare as c
signal.signal(signal.SIGINT, c.interrupt)
try: c.Driver({str(driver)!r}).run("launch")
except KeyboardInterrupt: print("stopped")"""
        script = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, text=True, start_new_session=True)
        limit = time.time() + 20
        while not (self.work / "started").exists() and time.time() < limit:
            time.sleep(0.02)
        os.killpg(script.pid, signal.SIGINT)  # what a terminal does: the whole foreground group gets it
        time.sleep(0.4)
        os.killpg(script.pid, signal.SIGINT)  # an impatient second one
        self.assertEqual(script.communicate()[0], "stopped\n")
        self.assertTrue((self.work / "cleaned").exists())

    def test_pictures_and_keys(self):
        program = self.work / "test"
        subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library", "-D", "TESTING", str(c.HERE / "driver.swift"),
                        str(c.HERE / "test_driver.swift"), "-o", str(program)], check=True)
        done = subprocess.run([str(program)], capture_output=True, text=True)
        self.assertEqual((done.returncode, done.stdout), (0, ""))

        def session(*command):  # neither program opens a window; one of them quits
            return json.loads(subprocess.run([str(program), "type", "--seconds", "1", "--keys", "2", "--", *command], capture_output=True, text=True).stdout)

        self.assertEqual(session("/bin/sleep", "60"), {"status": "ok", "reason": "no window appeared", "missing": ["source", "preview"],
                                                       "source": [None, None], "preview": [None, None]})
        self.assertEqual(session("/usr/bin/true"), {"status": "failed", "reason": "it quit by itself"})


if __name__ == "__main__":
    unittest.main()
