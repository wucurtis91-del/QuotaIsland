#!/bin/sh
# 岛上批准规则（Sources/IslandPals/Sessions/Approvals.swift）的检查：高风险命令、Antigravity「总是允许」的前缀和放行规则。
# 用法：sh Tools/approval-check/run.sh      全部通过时最后一行是 ALL PASS
# 不碰 App 的设置：「总是允许」名单写在一个临时的 UserDefaults 域里，跑完就删。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
sed 's/^import PalsCore$//' "$ROOT/Sources/IslandPals/Sessions/Approvals.swift" > "$OUT/Approvals.swift"
swiftc -swift-version 5 -o "$OUT/approval-check" \
  "$ROOT/Sources/IslandPals/Contracts/Contracts.swift" \
  "$ROOT/Sources/IslandPals/Sessions/Models.swift" \
  "$ROOT/Sources/IslandPals/Sessions/TurnEnd.swift" \
  "$ROOT/Sources/PalsCore/AntigravityRules.swift" \
  "$OUT/Approvals.swift" \
  "$DIR/main.swift" 2>&1 | grep -v "^$" || true
test -x "$OUT/approval-check"
defaults delete approval-check >/dev/null 2>&1 || true
"$OUT/approval-check"
defaults delete approval-check >/dev/null 2>&1 || true

# 第二部分：真的钩子程序和事件通道来回一趟（临时家目录，不碰正在运行的 App）
swift build -c release --product islandpals-hook >/dev/null
sed 's/^import PalsCore$//' "$ROOT/Sources/IslandPals/Bridge/EventServer.swift" > "$OUT/EventServer.swift"
mkdir -p "$OUT/rt"
cp "$DIR/roundtrip.swift" "$OUT/rt/main.swift"
swiftc -swift-version 5 -o "$OUT/roundtrip" "$ROOT/Sources/PalsCore/PalsCore.swift" "$OUT/EventServer.swift" "$OUT/rt/main.swift" 2>&1 | grep -E "error" || true
test -x "$OUT/roundtrip"
# Unix socket 的路径不能超过 104 字节，临时家目录放在短路径下
FAKEHOME=$(mktemp -d /tmp/ipals.XXXXXX)
trap 'rm -rf "$OUT" "$FAKEHOME"' EXIT
CFFIXED_USER_HOME="$FAKEHOME" "$OUT/roundtrip" "$ROOT/.build/release/islandpals-hook"
