#!/usr/bin/env python3
"""Writes Sources/MarkdownCore/EmojiTable.swift from GitHub's own list of emoji names.

    mkdir -p build/emoji-source   # a new, empty folder: what is in it is only read, never run
    curl -fsS -A curl -o build/emoji-source/emoji.json \\
      https://raw.githubusercontent.com/github/gemoji/fadaeaf1f1a9be82b321316a6c5502e43138b2f6/db/emoji.json
    curl -fsS -A curl -o build/emoji-source/github-emojis.json https://api.github.com/emojis
    python3 -I scripts/emoji-names.py build/emoji-source/emoji.json build/emoji-source/github-emojis.json

The second file is what github.com uses today. It holds addresses of pictures rather than characters, so it only serves
to compare the names, and may be left out. To update, look through the new files, then change COMMIT and SHA256 here.
"""
import hashlib
import json
import pathlib
import re
import sys

COMMIT = "fadaeaf1f1a9be82b321316a6c5502e43138b2f6"  # github/gemoji, fetched 2026-12-29, MIT license
SHA256 = "b174ae2aeb321b52f64adb9ff412f966a7f338839d780784dd15dcad702c2dd6"  # of its db/emoji.json
OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "Sources/MarkdownCore/EmojiTable.swift"


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    data = pathlib.Path(sys.argv[1]).read_bytes()
    if hashlib.sha256(data).hexdigest() != SHA256:
        sys.exit("This is not the file that SHA256 stands for.")

    emoji = {}
    for entry in json.loads(data):
        for name in entry["aliases"]:
            # The parser reads names backwards from their last colon and relies on this shape: a "_" between two letters
            # or digits is never a mark for italics. After "+" or "-" it would be one, and the parser frees the text
            # of a name, which such a mark must outlive.
            if not re.fullmatch(r"[a-z0-9+-]*[a-z0-9](_[a-z0-9]+)*", name) or len(name) > 40:
                sys.exit(f"Unexpected name: {name!r}")
            # Nothing that means something in HTML or in a Swift string. Keycaps start with an ASCII digit, # or *.
            if not re.fullmatch(r"[0-9#*]?[^\x00-\x7f]{1,10}", entry["emoji"]):
                sys.exit(f"Unexpected emoji for {name}: {entry['emoji']!r}")
            if name in emoji:
                sys.exit(f"Listed twice: {name}")
            emoji[name] = entry["emoji"]

    if len(sys.argv) == 3:
        github = json.loads(pathlib.Path(sys.argv[2]).read_bytes())
        unicode = {name for name, address in github.items() if "/emoji/unicode/" in address}
        print("Only on github.com:", sorted(unicode - set(emoji)) or "none")
        print("Not on github.com:", sorted(set(emoji) - unicode) or "none")
        print("Pictures without a character, left out:", ", ".join(sorted(set(github) - unicode)))

    # A space comes before every character of a name, so the lines are in the order of the names.
    table = "\n".join(sorted((f"{name} {e}" for name, e in emoji.items()), key=lambda line: line.encode()))
    OUTPUT.write_text(f'''\
// Made by scripts/emoji-names.py. Do not edit.
//
// From https://github.com/github/gemoji, db/emoji.json at commit {COMMIT}
// SHA-256 of that file: {SHA256}
// Copyright (c) 2019 GitHub, Inc. MIT license, in Resources/gemoji-LICENSE.txt.

enum EmojiTable {{
    static let count = {len(emoji)}
    /// SHA-256 of `lines`.
    static let sha256 = "{hashlib.sha256(table.encode()).hexdigest()}"

    /// A name, a space and its emoji on each line, sorted by the bytes of the names. One constant string, so there is
    /// nothing to build or load before `EmojiNames` can search it.
    static let lines: StaticString = """
{table}
"""
}}
''', encoding="utf-8")
    print(f"{len(emoji)} names, {len(table.encode())} bytes")


main()
