#!/bin/bash
# Builds for release and runs the benchmarks. Arguments go to `bench`: [core] [app] [scroll] [launch] [--json file]
# With `app -usesVimKeys YES` it types with Vim keys on. Sources/bench/main.swift explains.
# Benchmarks run one at a time on purpose; anything else running would distort them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
swift build -c release -q --package-path "$root"
exec "$(swift build -c release --show-bin-path --package-path "$root")/bench" "$@"
