#!/bin/sh
# 额度监控模块（Sources/IslandPals/Monitor）的检查：合成数据 + 假 agy / 假 codex + 本机真实数据各跑一遍。
# 用法：sh Tools/monitor-check/run.sh      全部通过时最后一行是 ALL PASS
# 只读：真实数据只读 ~/.claude.json 的额度缓存键、~/AI-Shared/quota/*.json 和 ~/.codex/sessions 里最近对话记录的末尾，
# 不改任何文件，默认不联网。
# MONITOR_CHECK_LIVE=1 sh Tools/monitor-check/run.sh   另外真的问一次 Claude 官方接口和 codex app-server（只打印条数和时间）。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
cp -R "$DIR/fakehome" "$DIR/quota" "$DIR/fixtures" "$OUT/"
swiftc -swift-version 5 -o "$OUT/monitor-check" \
  "$ROOT/Sources/IslandPals/Contracts/Contracts.swift" "$ROOT"/Sources/IslandPals/Monitor/*.swift "$DIR/main.swift"
"$OUT/monitor-check"
