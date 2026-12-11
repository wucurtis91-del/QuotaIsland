#!/bin/sh
# 吉祥物站在窗口上时的跟随规则（Stage/WindowRide.swift）和放回岛上的弹簧归位（Stage/HomingMotion.swift settle）的检查。
# 窗口轨迹是「点按墙纸以显示桌面」时实测的：滑走时第一帧就丢下，滑回来时每帧都跟；归位起步不跳、终点不跳、换目标连着。
# 用法：sh Tools/ride-check/run.sh      全部通过时最后一行是 ALL OK
# stubs.swift 是吉祥物图形部分的替身（PalFrame 等），只为把这两块真实代码单独编出来。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
S="$ROOT/Sources/IslandPals/Stage"
swiftc -swift-version 5 -o "$OUT/ride-check" "$DIR/main.swift" "$DIR/stubs.swift" \
  "$S/EscapeTimeline.swift" "$S/WindowRide.swift" "$S/WorldGeometry.swift" "$S/StageSpace.swift" "$S/HomingMotion.swift" "$S/PalPhysics.swift"
"$OUT/ride-check"
