#!/bin/bash
# Puts an app into a disk image, next to a link to the Applications folder. Usage: scripts/make-dmg.sh build/Sting.app Sting.dmg
# The window's picture and layout come from Resources/disk-image-template.dmg, which scripts/dmg-template.py makes.
set -euo pipefail
[[ $# == 2 && -d "$1" ]] || { echo "usage: $0 <app> <disk image>" >&2; exit 2; }
template="$(dirname "$0")/../Resources/disk-image-template.dmg"
work="$(mktemp -d)"
trap 'hdiutil detach -quiet -force "$work/disk" 2>/dev/null || true; rm -rf "$work"' EXIT

# These steps fail now and then while something else, such as a virus scanner, still reads the disk. So try again for a while.
disk() {
  for _ in {1..15}; do
    if hdiutil "$@" >"$work/log" 2>&1; then return; fi
    sleep 1
  done
  cat "$work/log" >&2
  echo "Could not make the disk image: hdiutil $1 failed." >&2
  return 1
}
disk convert "$template" -ov -format UDRW -o "$work/image.dmg"
disk attach -nobrowse -mountpoint "$work/disk" "$work/image.dmg"
ditto "$1" "$work/disk/Sting.app"
disk detach "$work/disk"
disk convert "$work/image.dmg" -ov -format ULMO -o "$2"
