#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -o "$out/check" "$root/Sources/IslandPals/App/HookInstaller.swift" \
    "$root/Sources/IslandPals/Bridge/CodexThreadMetadata.swift" "$root/Sources/IslandPals/Bridge/CodexWorkWatcher.swift" "$root/Tools/work-turn-check/main.swift"
"$out/check" "$@"
