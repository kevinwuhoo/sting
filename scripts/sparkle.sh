#!/bin/bash
# Downloads Sparkle, which updates released apps, unless it is already there. Prints its folder.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.1
checksum=a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628 # from Sparkle's Package.swift
folder="$PWD/.build/sparkle-$version"
if [[ ! -d "$folder" ]]; then
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  curl -fsSL -o "$work/sparkle.zip" "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip"
  echo "$checksum  $work/sparkle.zip" | shasum -a 256 -c - >&2
  mkdir -p .build "$work/sparkle"
  ditto -x -k "$work/sparkle.zip" "$work/sparkle"
  mv "$work/sparkle" "$folder"
fi
echo "$folder"
