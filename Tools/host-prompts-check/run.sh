#!/bin/sh
# 读 Claude 桌面版 main.log 的检查（Sources/IslandPals/Bridge/ClaudeHostPrompts.swift）。
# 用法：sh Tools/host-prompts-check/run.sh      全部通过时最后一行是 ALL PASS
# 只读写临时文件夹里的假日志，不碰真的 ~/Library/Logs/Claude。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -o "$OUT/host-prompts-check" \
  "$ROOT/Sources/IslandPals/Bridge/ClaudeHostPrompts.swift" \
  "$DIR/main.swift"
mkdir -p "$OUT/logs"
"$OUT/host-prompts-check" "$OUT/logs"
