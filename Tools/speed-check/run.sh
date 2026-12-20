#!/bin/sh
# 输出速度解析的实测：sh Tools/speed-check/run.sh <会话记录或对话库> …（单测在 Tests/IslandPalsTests/OutputSpeedTests.swift）
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -o "$OUT/speed-check" "$ROOT/Sources/PalsCore/OutputSpeed.swift" "$DIR/main.swift"
"$OUT/speed-check" "$@"
