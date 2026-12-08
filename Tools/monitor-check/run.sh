#!/bin/sh
# 额度监控模块（Sources/IslandPals/Monitor）的检查：合成数据 + 假 agy + 本机真实数据各跑一遍。
# 用法：sh Tools/monitor-check/run.sh      全部通过时最后一行是 ALL PASS
# 只读：真实数据只读 ~/.claude.json 的额度缓存键和 ~/AI-Shared/quota/*.json，不改任何文件。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
cp -R "$DIR/fakehome" "$DIR/quota" "$OUT/"
swiftc -swift-version 5 -o "$OUT/monitor-check" \
  "$ROOT/Sources/IslandPals/Contracts/Contracts.swift" "$ROOT"/Sources/IslandPals/Monitor/*.swift "$DIR/main.swift"
"$OUT/monitor-check"
