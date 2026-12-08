#!/bin/sh
# 回合结束判定（阶段做完不算做完）的检查。
# 用法：sh Tools/turn-check/run.sh [Antigravity 对话记录.jsonl …]    全部通过时最后一行是 ALL PASS
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -o "$OUT/turn-check" \
  "$ROOT/Sources/PalsCore/TurnSignals.swift" \
  "$ROOT/Sources/IslandPals/Sessions/TurnEnd.swift" \
  "$DIR/main.swift"
"$OUT/turn-check" "$@"
