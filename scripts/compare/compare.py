#!/usr/bin/env python3
"""Compares this editor with others: launch, typing and memory, in real windows. See "Comparing editors" in README.md.

It takes keyboard focus, so leave the Mac alone while it runs. It waits until you have not typed for 8 seconds, sends
keys only to the editor under test, and quits that editor at once if you press a key.
"""
import argparse
import contextlib
import json
import math
import os
import platform
import plistlib
import random
import shutil
import signal
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
COPY_ID = "local.compare."  # bundle ids of throwaway copies; cleaning up touches nothing without this prefix


# ---------------------------------------------------------------- documents

WORDS = ("render markdown native prompt response tokens editor parser layout latency block context scroll swift "
         "preview window structured quick model returns the a with").split()


def document(size):
    """The same realistic Markdown every time. It starts with a line that visibly moves when a letter is typed there."""
    rng = random.Random(1)

    def words(n):
        return " ".join(WORDS[int(rng.random() * len(WORDS))] for _ in range(n))

    makers = [
        lambda: f"## {words(5)}\n\n",
        lambda: "".join(f"- {words(8)}\n" for _ in range(5)) + "\n",
        lambda: "```swift\n" + "".join(f"let v{i} = compute({i})\n" for i in range(8)) + "```\n\n",
        lambda: "| a | b |\n|---|---|\n" + "".join(f"| {words(2)} | {words(2)} |\n" for _ in range(4)) + "\n",
        lambda: f"> {words(15)}\n\n",
        lambda: f"{words(40)} **{words(2)}** `{words(1)}` [{words(1)}](https://example.com)\n\n",
        lambda: f"{words(60)}\n\n",
    ]
    parts = ["quick words that open the document and move when a letter is typed here\n\n"]
    length = len(parts[0])
    while length < size:
        parts.append(makers[int(rng.random() * len(makers))]())
        length += len(parts[-1])
    return "".join(parts)


def parse_size(text):
    units = {"KB": 1000, "MB": 1000 ** 2}
    number, unit = text[:-2], text[-2:].upper()
    if unit not in units or not number.isdigit() or int(number) == 0:
        raise argparse.ArgumentTypeError(f"{text!r} is not a size such as 20KB or 10MB")
    return int(number) * units[unit]


# ---------------------------------------------------------------- editors

class Editor:
    """One editor and its throwaway profile. Everything it needs lives in `state`, which each run gets fresh."""
    key = name = app = binary = ""
    single = False  # one pane, so no preview to measure
    prime_steps = type_steps = "cmd+126"  # cmd+126 is Command-Up: start of the document
    copied = False  # run a copy with its own bundle id, because the app has no option for another profile
    environment = ()
    measures = ("launch", "cold", "type")  # what makes sense for this editor

    def __init__(self, work):
        self.source = Path(self.app)
        if not self.source.exists():
            self.source = ROOT / "build/compare/apps" / self.source.name  # downloads that you do not want to install
        self.home = work / self.key
        self.state, self.template = self.home / "state", self.home / "template"
        self.program_app = self.home / self.source.name if self.copied else self.source

    @property
    def doc(self):
        return self.state / "doc.md"

    @property
    def program(self):
        return str(self.program_app / "Contents/MacOS" / self.binary)

    def version(self):
        with open(self.source / "Contents/Info.plist", "rb") as f:
            return plistlib.load(f).get("CFBundleShortVersionString", "?")

    def problem(self):
        """Why this editor cannot be measured now, or None."""
        if not self.source.exists():
            return "not installed"
        if awaits_first_open(self.source):
            return "open it once yourself first, so that macOS has checked it"
        if self.copied:
            return None
        running = subprocess.run(["ps", "-axo", "comm="], capture_output=True, text=True).stdout.splitlines()
        return "you have it open" if any(p.startswith(f"{self.source}/") for p in running) else None

    def seed(self):
        """Writes the starting profile into `state`."""

    def command(self, priming=False):
        return [self.program, str(self.doc), "-ApplePersistenceIgnoreState", "YES"]

    def check(self):
        """After priming: what is wrong with the saved layout, or None."""

    def keep_preferences(self):
        """After priming: puts preferences that live outside `state` into it."""

    def restore_preferences(self):
        """Before every run: undoes what the last run changed outside `state`."""


class Ours(Editor):
    key, name, binary, copied = "ours", "Sting", "Sting", True
    app = ROOT / "build/Sting.app"


class TextEdit(Editor):
    key, name, binary, copied = "textedit", "TextEdit", "TextEdit", True
    app, single = "/System/Applications/TextEdit.app", True

    def command(self, priming=False):
        return super().command() + ["-RichText", "0"]


class Zed(Editor):
    key, name, binary, app = "zed", "Zed", "zed", "/Applications/Zed.app"
    prime_steps = "105,cmd+126"  # 105 is F13, bound to the preview below

    def seed(self):
        write_json(self.state / "user/config/settings.json", {
            "telemetry": {"diagnostics": False, "metrics": False}, "auto_update": False,
            "auto_install_extensions": {"html": False}, "session": {"trust_all_worktrees": True},
            "server_url": "http://127.0.0.1:9",  # nobody listens there: no network, and no login from your keychain
        })
        write_json(self.state / "user/config/keymap.json",
                   [{"context": "Editor", "bindings": {"f13": "markdown::OpenPreviewToTheSide"}}])

    def command(self, priming=False):
        return [self.program, "--user-data-dir", str(self.state / "user"), str(self.doc)]

    def check(self):
        beside = """SELECT 1 FROM items e JOIN items p ON p.workspace_id = e.workspace_id AND p.pane_id != e.pane_id
                    WHERE e.kind = 'Editor' AND p.kind = 'MarkdownPreviewView'"""
        found = any(query(db, beside) for db in self.state.glob("user/db/0-*/db.sqlite"))
        return None if found else "its preview is not open beside the text"


class VSCode(Editor):
    key, name, binary, app = "vscode", "VS Code", "Code", "/Applications/Visual Studio Code.app"
    prime_steps, type_steps = "105,cmd+18,cmd+126", "cmd+18,cmd+126"  # cmd+18 is Command-1: first editor group

    @property
    def environment(self):
        # Portable mode is the only way to keep it from reading or writing ~/.vscode/argv.json. It fixes the folder names below.
        return (f"VSCODE_PORTABLE={self.state}",)

    def seed(self):
        write_json(self.state / "argv.json", {"enable-crash-reporter": False})
        write_json(self.state / "user-data/User/settings.json", {
            "workbench.startupEditor": "none", "workbench.secondarySideBar.defaultVisibility": "hidden",
            "update.mode": "none", "telemetry.telemetryLevel": "off", "security.workspace.trust.enabled": False,
            "window.restoreWindows": "all", "workbench.welcomePage.experimentalOnboarding": False,  # its sign-in screen covers the window
        })
        write_json(self.state / "user-data/User/keybindings.json", [{"key": "f13", "command": "runCommands", "args": {"commands": [
            "workbench.action.closeSidebar", "workbench.action.closeAuxiliaryBar", "workbench.action.closePanel",
            "markdown.showPreviewToSide"]}}])

    def command(self, priming=False):  # after priming it reopens the document and preview by itself
        folders = [f"--{name}-dir={self.state / name}" for name in ("user-data", "extensions", "shared-data", "agent-plugins")]
        return [self.program, *folders, "--disable-extensions", "--skip-release-notes", "--use-inmemory-secretstorage"] + ([str(self.doc)] if priming else [])

    def check(self):
        for db in self.state.glob("user-data/User/workspaceStorage/*/state.vscdb"):
            saved = dict(query(db, "SELECT key, value FROM ItemTable"))
            layout = str(saved.get("memento/workbench.parts.editor", ""))
            if "files.fileEditorInput" in layout and "markdown.preview" in layout:
                bars = [b for b in ("sideBar", "auxiliaryBar", "panel") if str(saved.get(f"workbench.{b}.hidden")) != "true"]
                return f"it still shows its {' and '.join(bars)}" if bars else None
        return "its preview is not open beside the text"


class Obsidian(Editor):
    key, name, binary, app = "obsidian", "Obsidian", "Obsidian", "/Applications/Obsidian.app"

    @property
    def doc(self):
        return self.state / "vault/doc.md"

    def seed(self):
        vault = self.state / "vault"

        def leaf(name, mode):
            view = {"type": "markdown", "state": {"file": "doc.md", "mode": mode, "source": True}}
            return {"id": f"{name}t", "type": "tabs", "children": [{"id": name, "type": "leaf", "group": "g", "state": view}]}

        def side(name):
            return {"id": name, "type": "split", "children": [], "direction": "horizontal", "width": 200, "collapsed": True}

        write_json(self.state / "user/obsidian.json",
                   {"vaults": {"c0c0c0c0c0c0c0c0": {"path": str(vault), "ts": 1_700_000_000_000, "open": True}}, "updateDisabled": True})
        write_json(vault / ".obsidian/app.json", {})
        write_json(vault / ".obsidian/workspace.json", {
            "main": {"id": "m", "type": "split", "direction": "vertical", "children": [leaf("source", "source"), leaf("preview", "preview")]},
            "left": side("L"), "right": side("R"), "active": "source", "lastOpenFiles": ["doc.md"]})

    def command(self, priming=False):
        return [self.program, f"--user-data-dir={self.state / 'user'}", "--use-mock-keychain"]

    def check(self):
        saved = json.dumps(json.loads((self.state / "vault/.obsidian/workspace.json").read_text()).get("main", {}))
        return None if '"mode": "source"' in saved and '"mode": "preview"' in saved else "its preview is not open beside the text"


class MarkText(Editor):
    """Text is formatted where it is typed, so its one pane is both the source and the preview."""
    key, name, binary, app, single = "marktext", "MarkText", "marktext", "/Applications/MarkText.app", True
    type_steps = "focus,cmd+126"  # it opens without a caret

    def seed(self):
        write_json(self.state / "user/preferences.json", {
            "startUpAction": "blank", "restoreLayoutState": False, "restoreEditors": False})

    def command(self, priming=False):
        return [self.program, f"--user-data-dir={self.state / 'user'}", "--use-mock-keychain", "--disable-spellcheck", str(self.doc)]


class OpenSource(Editor):
    """A native open source editor. It runs as a copy with a home folder of its own, because some write into ~/Documents."""
    copied = True
    settings = {}

    @property
    def environment(self):
        return (f"CFFIXED_USER_HOME={self.state / 'home'}",)

    def seed(self):
        (self.state / "home/Documents").mkdir(parents=True)
        self.import_preferences(plistlib.dumps(self.preferences()))

    def import_preferences(self, data):
        subprocess.run(["defaults", "delete", COPY_ID + self.key], capture_output=True)
        subprocess.run(["defaults", "import", COPY_ID + self.key, "-"], input=data, check=True)

    def keep_preferences(self):
        data = subprocess.run(["defaults", "export", COPY_ID + self.key, "-"], capture_output=True, check=True).stdout
        (self.state / "preferences.plist").write_bytes(data)

    def restore_preferences(self):
        self.import_preferences((self.state / "preferences.plist").read_bytes())

    def preferences(self):
        return {"SUEnableAutomaticChecks": False, "SUHasLaunchedBefore": True, **self.settings}


class Clearly(OpenSource):
    """It shows either the text or the preview, never both, so each is measured as an editor of its own."""
    key, name, binary, app, single = "clearly", "Clearly (text)", "Clearly", "/Applications/Clearly.app", True
    prime_steps = type_steps = "cmd+19,cmd+18,cmd+126"  # Command-2, Command-1: only a change of mode puts the caret in the text
    settings = {"defaultViewMode": "edit", "launchBehavior": "blankDocument"}


class ClearlyPreview(Clearly):
    key, name = "clearlypreview", "Clearly (preview)"
    prime_steps, measures = "cmd+126", ("launch", "cold")  # nothing can be typed into a preview
    settings = {"defaultViewMode": "preview", "launchBehavior": "blankDocument"}


class MarkEdit(OpenSource):
    key, name, binary, app, single = "markedit", "MarkEdit", "MarkEdit", "/Applications/MarkEdit.app", True


class MiaoYan(OpenSource):
    """It keeps a library, a folder of notes, so the document gets a folder to itself."""
    key, name, binary, app = "miaoyan", "MiaoYan", "MiaoYan", "/Applications/MiaoYan.app"
    prime_steps = "cmd+19,cmd+126"  # Command-2 hides both of its lists, so that text and preview fill the window
    type_steps = "focus,cmd+126"  # it opens with the caret in a list

    @property
    def doc(self):
        return self.state / "notes/doc.md"

    def seed(self):
        super().seed()
        self.doc.parent.mkdir()

    def preferences(self):
        return {**super().preferences(), "isFirstLaunch": False, "hasFixedInitialization": True, "splitViewMode": True,
                "storageUrl": str(self.doc.parent)}


EDITORS = {e.key: e for e in (Ours, Zed, VSCode, Obsidian, MarkText, TextEdit, Clearly, ClearlyPreview, MarkEdit, MiaoYan)}


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=1))


def query(database, sql):
    connection = sqlite3.connect(str(database))
    try:
        return connection.execute(sql).fetchall()
    except sqlite3.Error:
        return []
    finally:
        connection.close()


def awaits_first_open(app):
    """A download that you have not yet opened yourself. macOS would ask about it, or a copy would sidestep that question."""
    mark = subprocess.run(["xattr", "-p", "com.apple.quarantine", str(app)], capture_output=True, text=True).stdout
    return bool(mark) and not int(mark.split(";")[0], 16) & 0x40


# ---------------------------------------------------------------- profiles

def copy_app(editor):
    """A copy with its own bundle id, so its preferences, recent files and saved windows are not the user's."""
    editor.home.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cp", "-R", "-X", str(editor.source), str(editor.program_app)], check=True)
    shutil.rmtree(editor.program_app / "Contents/PlugIns", ignore_errors=True)  # macOS would register Finder previews and the like
    info = editor.program_app / "Contents/Info.plist"
    with open(info, "rb") as f:
        plist = plistlib.load(f)
    plist["CFBundleIdentifier"] = COPY_ID + editor.key
    plist.pop("CFBundleURLTypes", None)
    for kind in plist.get("CFBundleDocumentTypes", []):
        kind["LSHandlerRank"] = "None"  # never offer the copy in Finder
    info.chmod(0o644)
    with open(info, "wb") as f:
        plistlib.dump(plist, f)
    subprocess.run(["codesign", "--force", "--sign", "-", str(editor.program_app)], check=True, capture_output=True)


def seed(editor):
    shutil.rmtree(editor.state, ignore_errors=True)
    editor.state.mkdir(parents=True)
    editor.seed()


def keep_as_template(editor):
    editor.keep_preferences()
    for path in list(editor.state.rglob("*")):
        if path.name.startswith("Singleton") or not (path.is_dir() or path.is_file() or path.is_symlink()):
            path.unlink()  # locks and sockets of the instance that just quit
    shutil.rmtree(editor.template, ignore_errors=True)
    clone(editor.state, editor.template)


def reset(editor, text):
    shutil.rmtree(editor.state, ignore_errors=True)
    clone(editor.template, editor.state)
    editor.restore_preferences()
    editor.doc.write_text(text)


def clone(source, target):
    subprocess.run(["cp", "-c", "-R", str(source), str(target)], check=True)


def clean_up(work, library=Path.home() / "Library", user=Path(os.confstr(65536)).parent):  # _CS_DARWIN_USER_DIR: /var/folders/…/0
    """Removes the work folder and what macOS stored for the copies."""
    if library == Path.home() / "Library":
        for key, editor in EDITORS.items():
            if editor.copied:
                subprocess.run(["defaults", "delete", COPY_ID + key], capture_output=True)
    folders = [library / d for d in ("Preferences", "Saved Application State", "Autosave Information", "Caches", "WebKit", "HTTPStorages", "Application Support",
                                     "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments")]
    for folder in [*folders, user / "C", user / "T"]:
        for path in [*folder.glob(f"{COPY_ID}*"), *folder.glob(f"com.apple.WebKit.*+{COPY_ID}*")]:  # the second: WebKit's helpers
            if path.is_dir():
                shutil.rmtree(path, ignore_errors=True)
            else:
                with contextlib.suppress(OSError):
                    path.unlink()
    shutil.rmtree(work, ignore_errors=True)


# ---------------------------------------------------------------- running

def schedule(editors, sizes, measures, rounds, sessions, seed):
    """Every round holds each combination once, in a random order that depends only on the seed."""
    rng, jobs = random.Random(seed), []
    for number in range(max(rounds, sessions)):
        block = [dict(round=number + 1, editor=e, size=s, measure=m) for e in editors for s in sizes for m in measures
                 if m in getattr(EDITORS.get(e), "measures", measures) and number < (sessions if m == "type" else rounds)]
        rng.shuffle(block)
        jobs += block
    return jobs


def watch_seconds(size):
    """How long a launch is watched, and when memory is read."""
    return 12 if size <= 2_000_000 else 30


class Driver:
    def __init__(self, path):
        self.path = path

    @classmethod
    def build(cls):
        source, target = HERE / "driver.swift", ROOT / "build/compare/driver"
        if not target.exists() or target.stat().st_mtime < source.stat().st_mtime:
            target.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["swiftc", "-O", "-parse-as-library", "-swift-version", "6", str(source), "-o", str(target)], check=True)
        return cls(str(target))

    def run(self, *arguments):
        # A bare environment: variables such as ELECTRON_RUN_AS_NODE from a terminal would change how editors start.
        environment = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "LANG")}
        # In its own session Control-C reaches only this script, which then lets the driver quit the editor and waits for that.
        driver = subprocess.Popen([self.path, *map(str, arguments)], stdout=subprocess.PIPE, text=True, env=environment, start_new_session=True)
        try:
            text = driver.communicate()[0]
        except KeyboardInterrupt:
            driver.terminate()
            driver.wait()
            raise
        try:
            return json.loads(text.splitlines()[-1])
        except (IndexError, ValueError):
            return {"status": "failed", "reason": f"the driver stopped with code {driver.returncode}"}


def interrupt(*_):
    """Control-C, or the terminal closing: ends the measuring. What follows is cleaning up, so no signal may end that."""
    for s in SIGNALS:
        signal.signal(s, signal.SIG_IGN)
    raise KeyboardInterrupt


SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def options_for(editor):
    return [*(["--single"] if editor.single else []), *(x for e in editor.environment for x in ("--env", e))]


def prime(driver, editor, shots):
    """Starts the editor once so it saves its own window layout and fills its caches. Returns a problem or None."""
    for _ in range(3):
        seed(editor)
        editor.doc.write_text(document(20_000))
        result = driver.run("prime", "--seconds", 20, "--setup", editor.prime_steps, "--shot", shots / f"{editor.key}-primed.png",
                            *options_for(editor), "--", *editor.command(priming=True))
        if result["status"] == "ok":
            problem = editor.check()
            if problem is None:
                keep_as_template(editor)
            return problem
        if result["status"] == "failed":
            break
    return result.get("reason", result["status"])


def measure(driver, editor, job, options, text, shots):
    reset(editor, text)
    seconds = watch_seconds(job["size"])
    if job["measure"] == "cold":
        left = driver.run("evict", editor.program_app, editor.state)
        if left["status"] != "ok" or left["after"] > left["pages"] / 100:
            return {"status": "failed", "reason": "its files would not leave the page cache", "evicted": left}
    flags = ["--shot", shots / f"{editor.key}-{job['size']}-{job['measure']}.png", *options_for(editor)]
    if not editor.single:
        flags += ["--like", shots / f"{editor.key}-primed.png"]
    if job["measure"] == "type":
        return driver.run("type", "--seconds", seconds, "--keys", options.keys, "--setup", editor.type_steps, *flags, "--", *editor.command())
    return driver.run("launch", "--seconds", seconds, "--keys", 0, *flags, "--", *editor.command())


def run_all(driver, editors, jobs, options, record, shots):
    """Runs the jobs. One that the user interrupted gets a second chance at the end; three in a row end the session."""
    texts = {s: document(s) for s in options.sizes}
    queue, in_a_row = list(jobs), 0
    while queue:
        job = queue.pop(0)
        result = measure(driver, editors[job["editor"]], job, options, texts[job["size"]], shots)
        record({"kind": "run", **job, "load": round(os.getloadavg()[0], 2), **result})
        print(f"  {job['round']:>2} {job['editor']:<9}{label(job['size']):<6}{job['measure']:<7}{brief(result)}", flush=True)
        if result["status"] in ("skipped", "aborted"):
            in_a_row += 1
            if in_a_row == 3:
                record({"kind": "stopped", "reason": "interrupted three times in a row", "left": len(queue) + 1})
                return print("You seem to be using the Mac, so I stopped here.")
            if "again" not in job:
                queue.append({**job, "again": True})
        else:
            in_a_row = 0


def brief(result):
    if result["status"] != "ok":
        return f"{result['status']}: {result.get('reason', '')}"
    late = "".join(f", no {pane} in time" for pane in result["missing"])
    if "memory" in result:
        return f"text {show(result['source'])}, preview {show(result['preview'])}, {show(total(result), ' MB')}{late}"
    return f"text {show(median(result['source']))}, preview {show(median(result['preview']))}{late}"


# ---------------------------------------------------------------- statistics

def number(value):
    """Null in the raw data means "not within the time limit", which counts as slower than anything measured."""
    return math.inf if value is None else value


def median(values):
    return statistics.median(map(number, values)) if values else None


def quantile(values, q):
    return sorted(map(number, values))[max(0, math.ceil(len(values) * q) - 1)]


def interval(values):
    """A 95% confidence interval for the median, from ranks alone, so skew and outliers do no harm. Needs 6 values."""
    s, n = sorted(map(number, values)), len(values)
    best, below = None, 0.0
    for k in range(n // 2):
        below += math.comb(n, k) / 2 ** n  # chance that at most k values fall below the true median
        if 1 - 2 * below < 0.95:
            break
        best = (s[k], s[n - 1 - k])
    return best


def verdict(values, ours):
    """How `values` compare with ours; lower is better. Overlapping intervals are a tie."""
    a, b = interval(values), interval(ours)
    if a is None or b is None:
        return ""
    return "better" if a[1] < b[0] else "worse" if a[0] > b[1] else "tie"


# ---------------------------------------------------------------- summary

def label(size):
    return f"{size // 1_000_000}MB" if size % 1_000_000 == 0 else f"{size // 1000}KB"


def show(value, unit=" ms"):
    return "–" if value is None else "over the limit" if value == math.inf else f"{value:.0f}{unit}"


def cell(values, ours, unit=" ms"):
    text, span = show(median(values), unit), interval(values)
    if span:
        text += f" ({show(span[0], '')}–{show(span[1], '')})"
    return f"{text} {verdict(values, ours)}".strip()


def total(run):
    if "source" in run["missing"]:
        return None  # without the document on screen the reading says nothing
    return sum(p["mb"] for p in run["memory"])


def table(runs, editors, columns):
    """One row per editor. Each column has a name, the value of one run, and a unit."""
    rows = ["| | " + " | ".join(name for name, _, _ in columns) + " | runs |", "|---" * (len(columns) + 2) + "|"]
    for key, e in editors.items():
        mine, row = [r for r in runs if r["editor"] == key], []
        for name, value, unit in columns:
            if name.startswith("preview") and e["single"]:
                row.append("none")
            elif mine:
                ours = [] if key == "ours" else [value(r) for r in runs if r["editor"] == "ours"]
                row.append(cell([value(r) for r in mine], ours, unit))
        if mine:
            rows.append(f"| {e['name']} | {' | '.join(row)} | {len(mine)} |")
    return rows


def summarize(records):
    meta = next(r for r in records if r["kind"] == "meta")
    runs = [r for r in records if r["kind"] == "run"]
    good = [r for r in runs if r["status"] == "ok"]
    editors = meta["editors"]
    out = ["# Editor comparison", "",
           f"{meta['date']}, {meta['machine']}, macOS {meta['macos']}, {meta['power']}. Seed {meta['seed']}.",
           "Versions: " + ", ".join(f"{e['name']} {e['version']}" for e in editors.values()) + ".", "",
           "Each number is a median with its 95% interval. Better, worse and tie compare with Sting: "
           "overlapping intervals are a tie, and fewer than 6 runs get no verdict. Over the limit means later than the memory "
           "reading for a launch and later than 15 s for a key; it counts as slower than any time."]
    for size in sorted({r["size"] for r in runs}):
        launch = [("window", lambda r: r["window"], " ms"), ("text", lambda r: r["source"], " ms"), ("preview", lambda r: r["preview"], " ms"),
                  (f"memory after {meta['watch'][str(size)]} s", total, " MB")]
        # Keys within one session are not independent, so each session counts once, as its median and its 90th percentile.
        typing = [("text", lambda r: median(r["source"]), " ms"), ("preview", lambda r: median(r["preview"]), " ms"),
                  ("text, slowest tenth", lambda r: quantile(r["source"], 0.9), " ms"),
                  ("preview, slowest tenth", lambda r: quantile(r["preview"], 0.9), " ms")]
        for measure, title, columns in (("launch", "launch, files cached", launch), ("cold", "launch, the app's own files not cached", launch),
                                        ("type", "key to screen", typing)):
            picked = [r for r in good if r["size"] == size and r["measure"] == measure]
            if picked:
                out += ["", f"## {label(size)}: {title}", "", *table(picked, editors, columns)]
            if picked and measure == "launch":
                out += ["", "Memory by process, medians in MB:", "", *memory_by_process(editors, picked)]

    def count(lines):
        return [f"- {line} ({n}x)" for line, n in sorted(Counter(lines).items())]

    def what(r):
        return f"{editors[r['editor']]['name']}, {label(r['size'])} {r['measure']}"

    def over_the_limit(r):
        """Why times of this run are missing. Each reason is listed, so that no "over the limit" stays unexplained."""
        if "reason" in r:
            return [r["reason"]]
        late = "a key did not show in its {} in time, or that kept changing" if r["measure"] == "type" else "its {} was still changing at the end"
        return [f"its {pane} did not show the document in time; look at the picture" if pane in r["missing"] else late.format(pane)
                for pane in ("source", "preview")[:1 if editors[r["editor"]]["single"] else 2]
                if None in (r[pane] if r["measure"] == "type" else [r[pane]])]

    lines = count(f"{what(r)}: {r['status']}, {r['reason']}" for r in runs if r["status"] != "ok")
    lines += count(f"{what(r)}: over the limit, because {why}" for r in good for why in over_the_limit(r))
    lines += [f"- {name}: not measured, {why}" for name, why in meta["left_out"].items()]
    lines += [f"- Stopped early, {r['reason']}: {r['left']} runs were left." for r in records if r["kind"] == "stopped"]
    out += ["", "## Problems", "", *(lines or ["None: nothing was skipped, aborted, failed or missing."])]
    return "\n".join(out) + "\n"


def memory_by_process(editors, runs):
    lines = []
    for key, e in editors.items():
        mine = []
        for r in runs:
            if r["editor"] == key:
                mine.append(Counter())
                for p in r["memory"]:
                    mine[-1][p["name"]] += p["mb"]
        typical = {name: statistics.median(m[name] for m in mine) for name in set().union(*mine)}
        if typical:
            lines.append(f"- {e['name']}: " + ", ".join(f"{n} {mb:.0f}" for n, mb in sorted(typical.items(), key=lambda x: (-x[1], x[0]))))
    return lines


# ---------------------------------------------------------------- command line

def parse(arguments):
    parser = argparse.ArgumentParser(prog="scripts/compare/compare.py", description=__doc__.split("\n\n")[0], epilog=__doc__.split("\n\n")[1])
    parser.add_argument("--editors", default=",".join(EDITORS), help="comma-separated; default: every installed one of %(default)s")
    parser.add_argument("--sizes", default="20KB,1MB", help="document sizes, such as 20KB,1MB,10MB (default: %(default)s)")
    parser.add_argument("--measure", default="launch,type", help="any of launch, cold, type (default: %(default)s)")
    parser.add_argument("--rounds", type=int, help="launches per editor and size (default: 12)")
    parser.add_argument("--sessions", type=int, help="typing sessions per editor and size (default: 6)")
    parser.add_argument("--keys", type=int, default=20, help="timed keys per typing session (default: %(default)s)")
    parser.add_argument("--seed", type=int, help="repeats the order of an earlier run (default: a new one, which is printed)")
    parser.add_argument("--quick", action="store_true", help="2 launches and 1 typing session at 20KB: does it work at all?")
    parser.add_argument("--dry-run", action="store_true", help="make the profiles and print the order, but open nothing")
    o = parser.parse_args(arguments)
    if o.quick:
        o.sizes = "20KB"
    o.rounds = o.rounds if o.rounds is not None else 2 if o.quick else 12
    o.sessions = o.sessions if o.sessions is not None else 1 if o.quick else 6
    if min(o.rounds, o.sessions, o.keys) < 1:
        parser.error("rounds, sessions and keys start at 1")
    try:
        o.sizes = list(dict.fromkeys(parse_size(s) for s in o.sizes.split(",")))
    except argparse.ArgumentTypeError as error:
        parser.error(str(error))
    for field, known in (("editors", EDITORS), ("measure", ("launch", "cold", "type"))):
        chosen = list(dict.fromkeys(getattr(o, field).split(",")))
        for c in chosen:
            if c not in known:
                parser.error(f"unknown {field.rstrip('s')} {c!r}; choose from {', '.join(known)}")
        setattr(o, field, chosen)
    o.seed = o.seed if o.seed is not None else int(time.time())
    return o


def system(*command):
    return subprocess.run(command, capture_output=True, text=True).stdout.strip()


def minutes(jobs, options):
    each = {"launch": lambda s: s + 2, "cold": lambda s: s + 3, "type": lambda s: s / 2 + 6 + options.keys * 0.6}
    return math.ceil(sum(each[j["measure"]](watch_seconds(j["size"])) for j in jobs) / 60)


def main(arguments=None):
    o = parse(arguments)
    # Not the user's own temporary folder: its long path pushes editors' sockets over the limit of 103 characters.
    for s in SIGNALS:
        signal.signal(s, interrupt)
    work = Path(tempfile.mkdtemp(prefix="compare-", dir="/private/tmp"))
    records = []
    try:
        editors, left_out = {}, {}
        for key in o.editors:
            editor = EDITORS[key](work)
            problem = editor.problem()
            if problem:
                left_out[editor.name] = problem
                print(f"Leaving out {editor.name}: {problem}.")
                continue
            if editor.copied:
                copy_app(editor)
            editors[key] = editor
        if not editors:
            sys.exit("No editor to measure. Build ours with scripts/build-app.sh.")
        if o.dry_run:
            for editor in editors.values():
                seed(editor)
                print(f"{editor.name} {editor.version()}: {' '.join(editor.command())}")
            for job in schedule(editors, o.sizes, o.measure, o.rounds, o.sessions, o.seed):
                print(f"  {job['round']:>2} {job['editor']:<9}{label(job['size']):<6}{job['measure']}")
            return print(f"Seed {o.seed}")

        driver = Driver.build()
        allowed = driver.run("check")
        missing = [n for n, f in (("Screen Recording", "screenRecording"), ("Accessibility", "accessibility")) if not allowed.get(f)]
        if missing:
            sys.exit(f"Allow {' and '.join(missing)} for your terminal in System Settings > Privacy & Security, then start again.")
        out = ROOT / "build/compare" / time.strftime("%Y-%m-%d-%H%M%S")
        shots = out / "windows"
        shots.mkdir(parents=True)
        print(f"Seed {o.seed}. Leave the Mac alone now; any key stops the current run, Control-C stops everything.")
        for key, editor in list(editors.items()):
            print(f"Preparing {editor.name}", flush=True)
            problem = prime(driver, editor, shots)
            if problem:
                left_out[editor.name] = problem
                print(f"Leaving out {editor.name}: {problem}.")
                del editors[key]
        if not editors:
            sys.exit("No editor could be prepared.")
        jobs = schedule(editors, o.sizes, o.measure, o.rounds, o.sessions, o.seed)
        print(f"{len(jobs)} runs, about {minutes(jobs, o)} minutes.")
        with open(out / "results.jsonl", "x") as raw:
            def record(entry):
                records.append(entry)
                raw.write(json.dumps(entry) + "\n")
                raw.flush()

            record({"kind": "meta", "date": time.strftime("%Y-%m-%d %H:%M"), "seed": o.seed, "macos": platform.mac_ver()[0],
                    "machine": system("sysctl", "-n", "machdep.cpu.brand_string"), "power": "battery" if "Battery" in system("pmset", "-g", "ps").split("\n")[0] else "mains power",
                    "editors": {k: {"name": e.name, "version": e.version(), "single": e.single} for k, e in editors.items()},
                    "left_out": left_out, "watch": {str(s): watch_seconds(s) for s in o.sizes}})
            try:
                run_all(driver, editors, jobs, o, record, shots)
            except KeyboardInterrupt:
                record({"kind": "stopped", "reason": "Control-C", "left": len(jobs) - sum(r["kind"] == "run" for r in records)})
        text = summarize(records)
        (out / "summary.md").write_text(text)
        print(f"\n{text}\nSaved in {out}")
    finally:
        for s in SIGNALS:
            signal.signal(s, signal.SIG_IGN)
        clean_up(work)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit("Stopped.")
