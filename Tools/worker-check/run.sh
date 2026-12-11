#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 "$root/Sources/IslandPals/Bridge/CodexWorkerGroups.swift" "$root/Tools/worker-check/main.swift" -o "$out/check"
"$out/check"
