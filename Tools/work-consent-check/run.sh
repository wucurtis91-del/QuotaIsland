#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -o "$out/check" "$root/Sources/IslandPals/Bridge/WorkConsentWatcher.swift" "$root/Tools/work-consent-check/main.swift"
"$out/check"
