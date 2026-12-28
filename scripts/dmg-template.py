#!/usr/bin/env python3
"""Makes Resources/disk-image-template.dmg: the disk image that people download, without the app.

Only needed to change how its window looks:
    node docs/art/disk-image.mjs                       draws the picture, build/disk-image-background.png
    pip install ds_store && scripts/dmg-template.py    puts it into the template

scripts/make-dmg.sh copies the app into the template instead of starting with an empty disk, because Finder
finds the picture by the disk's ID, which every new disk image gets anew. The layout is written directly,
because letting Finder do it needs a desktop, which a build machine may not have.
"""
import shutil
import subprocess
import tempfile
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias, Bookmark

root = Path(__file__).parent.parent
volume = Path("/Volumes/Sting")
if volume.exists():
    raise SystemExit("Eject the disk called Sting first.")


def hdiutil(*arguments):
    subprocess.run(["hdiutil", *map(str, arguments)], check=True)


with tempfile.TemporaryDirectory() as folder:
    disk = f"{folder}/template.dmg"
    hdiutil("create", "-quiet", "-size", "64m", "-fs", "HFS+", "-volname", "Sting", disk)  # empty space takes no room in the download
    hdiutil("attach", "-quiet", "-nobrowse", disk)
    try:
        picture = volume / ".background.png"
        shutil.copyfile(root / "build/disk-image-background.png", picture)
        (volume / "Applications").symlink_to("/Applications")
        with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
            store["."]["vSrn"] = ("long", 1)
            store["."]["icvl"] = ("type", b"icnv")
            store["."]["pBBk"] = Bookmark.for_file(str(picture))
            store["."]["bwsp"] = {
                "WindowBounds": "{{240, 240}, {660, 452}}",  # the picture is 660 x 420, and the title bar takes 32
                "ShowSidebar": False,
                "ContainerShowSidebar": False,
                "ShowToolbar": False,
                "ShowStatusBar": False,
                "ShowPathbar": False,
                "ShowTabView": False,
            }
            store["."]["icvp"] = {
                "viewOptionsVersion": 1,
                "backgroundType": 2,
                "backgroundImageAlias": Alias.for_file(str(picture)).to_bytes(),
                "backgroundColorRed": 1.0,
                "backgroundColorGreen": 1.0,
                "backgroundColorBlue": 1.0,
                "iconSize": 128.0,
                "textSize": 13.0,
                "gridSpacing": 100.0,
                "gridOffsetX": 0.0,
                "gridOffsetY": 0.0,
                "arrangeBy": "none",
                "labelOnBottom": True,
                "showIconPreview": True,
                "showItemInfo": False,
            }
            # The same positions as in docs/art/disk-image.mjs.
            store["Sting.app"]["Iloc"] = (180, 180)
            store["Applications"]["Iloc"] = (480, 180)
    finally:
        hdiutil("detach", "-quiet", volume)
    hdiutil("convert", "-quiet", disk, "-ov", "-format", "ULMO", "-o", root / "Resources/disk-image-template.dmg")
