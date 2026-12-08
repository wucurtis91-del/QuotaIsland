#!/bin/sh
# 吉祥物动作包（Sources/IslandPals/Mascot/MascotPack.swift + Resources/Mascots/*.json）自检。
# 用法：sh Tools/mascot-check/run.sh      全部通过时最后一行是 PACKS OK crab=<n> robot=<n> star=<n>
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -o "$OUT/mascot-check" \
  "$ROOT/Sources/IslandPals/Contracts/Contracts.swift" \
  "$ROOT/Sources/IslandPals/Mascot/MascotPack.swift" \
  "$DIR/main.swift"
"$OUT/mascot-check" "$ROOT"
