#!/bin/sh
# 钩子安装器（Sources/IslandPals/App/HookInstaller.swift）和 scripts/install_hooks.py 的检查。
# 用法：sh Tools/hook-check/run.sh      全部通过时最后一行是 ALL PASS
# 只在临时文件夹里读写（假家目录 + 假钩子程序），不碰真实的 ~/.claude、~/.codex、~/.gemini。
set -e
DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$DIR/../.." && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
PY=python3

swiftc -swift-version 5 -o "$OUT/hook-check" "$ROOT/Sources/IslandPals/App/HookInstaller.swift" "$DIR/main.swift"

# 1) 纯变换 + 读写文件
mkdir -p "$OUT/unit"
"$OUT/hook-check" unit "$OUT/unit"

# 2) 写出的文本和 Python json.dumps 一样
"$PY" -I -c 'import json,sys; sys.stdout.write(json.dumps(json.load(open(sys.argv[1], encoding="utf-8")), ensure_ascii=False, indent=2))' \
  "$DIR/fixtures/writer-sample.json" > "$OUT/writer-expected.txt"
"$OUT/hook-check" writer "$DIR/fixtures/writer-sample.json" "$OUT/writer-expected.txt"

# 3) App 和 Python 脚本对同一份配置写出逐字节一样的文件（钩子程序路径带空格，检查引号）
BIN="$OUT/Quota Island.app/Contents/MacOS/islandpals-hook"
mkdir -p "$(dirname "$BIN")"
printf '#!/bin/sh\nexit 0\n' > "$BIN"
chmod +x "$BIN"
for H in sw py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config"
  cp "$DIR/fixtures/claude-settings.json" "$OUT/$H/.claude/settings.json"
  cp "$DIR/fixtures/codex-hooks.json" "$OUT/$H/.codex/hooks.json"
  cp "$DIR/fixtures/gemini-hooks.json" "$OUT/$H/.gemini/config/hooks.json"
  chmod 600 "$OUT/$H/.codex/hooks.json"
done
pyhook() { H=$1; shift; HOME="$OUT/$H" ISLANDPALS_HOOK_BIN="$BIN" "$PY" -I "$ROOT/scripts/install_hooks.py" "$@"; }
# same 说明 [Swift 的家目录 Python 的家目录 [文件…]]
same() {
  A=${2:-sw}; B=${3:-py}; LABEL=$1
  shift; [ $# -ge 2 ] && shift 2
  [ $# -gt 0 ] || set -- .claude/settings.json .codex/hooks.json .gemini/config/hooks.json
  for F in "$@"; do
    if cmp -s "$OUT/$A/$F" "$OUT/$B/$F"; then
      echo "ok: $LABEL：$F 两边逐字节一样"
    else
      echo "FAIL: $LABEL：$F 两边不一样"
      diff "$OUT/$A/$F" "$OUT/$B/$F" || true
      exit 1
    fi
  done
}
backups() { find "$OUT/$1" -name '*.bak-islandpals-*' | wc -l | tr -d ' '; }

"$OUT/hook-check" apply "$OUT/sw" "$BIN" install
pyhook py --codex
same "接入后"
[ "$(stat -f %Lp "$OUT/sw/.codex/hooks.json")" = 600 ] && [ "$(stat -f %Lp "$OUT/py/.codex/hooks.json")" = 600 ] \
  && echo "ok: 两边都保留了 600 权限" || { echo "FAIL: 权限变了"; exit 1; }
[ "$(backups sw)" = 3 ] && [ "$(backups py)" = 3 ] && echo "ok: 两边各留 3 个备份" || { echo "FAIL: 备份数量不对"; exit 1; }

# 两边互认：Python 写的 App 认作最新，App 写的 Python 认作最新；再装一次都不写
"$OUT/hook-check" status "$OUT/py" "$BIN" current
N=$(pyhook sw --status | grep -c '已装，是最新的' || true)
[ "$N" = 3 ] && echo "ok: Python --status 认 App 写的三家都是最新" || { pyhook sw --status; echo "FAIL: Python 不认 App 写的"; exit 1; }
"$OUT/hook-check" apply "$OUT/py" "$BIN" install >/dev/null
pyhook sw --codex >/dev/null
[ "$(backups sw)" = 3 ] && [ "$(backups py)" = 3 ] && echo "ok: 已经是最新时两边都不写、不备份" || { echo "FAIL: 最新时又写了"; exit 1; }
same "重复接入后"

# 移除：两边结果一样，别人的条目都还在
"$OUT/hook-check" apply "$OUT/sw" "$BIN" uninstall
pyhook py --uninstall
same "移除后"
"$OUT/hook-check" status "$OUT/sw" "$BIN" notInstalled
grep -q 'afplay /System/Library/Sounds/Glass.aiff' "$OUT/sw/.claude/settings.json" \
  && grep -q 'realtime_sync.py --codex-hook stop' "$OUT/sw/.codex/hooks.json" \
  && grep -q 'lid-ai-guard' "$OUT/sw/.gemini/config/hooks.json" \
  && ! grep -q 'islandpals-hook' "$OUT/sw/.claude/settings.json" "$OUT/sw/.codex/hooks.json" "$OUT/sw/.gemini/config/hooks.json" \
  && echo "ok: 移除后别人的钩子都在、我们的一条不剩" || { echo "FAIL: 移除结果不对"; exit 1; }

# 不是合法 JSON 的文件 Python 也不动
printf '{ "a": 1, }' > "$OUT/py/.claude/settings.json"
pyhook py --codex | grep -q '不是合法的 JSON' && [ "$(cat "$OUT/py/.claude/settings.json")" = '{ "a": 1, }' ] \
  && echo "ok: Python 遇到坏 JSON 不动它" || { echo "FAIL: Python 改了坏 JSON"; exit 1; }

# 位置：Stop = [我们的（旧程序）, 别人的]，换程序后两边都是 [我们的（新）, 别人的]，逐字节一样
OLD=/old/Old.app/Contents/MacOS/islandpals-hook
for H in pos-sw pos-py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config"
  printf '{"model": "opus", "hooks": {"Stop": [{"matcher": "", "hooks": [{"type": "command", "command": "%s claude", "timeout": 5}]}, {"matcher": "", "hooks": [{"type": "command", "command": "afplay x.aiff"}]}]}}\n' "$OLD" > "$OUT/$H/.claude/settings.json"
  printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "%s codex", "timeout": 5}]}, {"hooks": [{"type": "command", "command": "sync.sh"}]}], "PreToolUse": [{"hooks": [{"type": "command", "command": "lint.sh"}]}, {"hooks": [{"type": "command", "command": "%s codex", "timeout": 5}]}]}}\n' "$OLD" "$OLD" > "$OUT/$H/.codex/hooks.json"
done
"$OUT/hook-check" apply "$OUT/pos-sw" "$BIN" install >/dev/null
pyhook pos-py --codex > "$OUT/pos-py.txt"
same "换程序后的位置" pos-sw pos-py
"$PY" -I - "$OUT/pos-sw" "$BIN" <<'PYEOF' && echo "ok: 位置：我们的新组在原来的位置，别人的组位置不变" || { echo "FAIL: 位置变了"; exit 1; }
import json, sys
home, b = sys.argv[1], sys.argv[2]
c = json.load(open(home + "/.claude/settings.json"))["hooks"]["Stop"]
x = json.load(open(home + "/.codex/hooks.json"))["hooks"]
ok = (len(c) == 2 and c[0]["hooks"][0]["command"].startswith("'" + b + "'") and c[1]["hooks"][0]["command"] == "afplay x.aiff"
      and len(x["Stop"]) == 2 and x["Stop"][0]["hooks"][0]["command"].startswith("'" + b + "'") and x["Stop"][1]["hooks"][0]["command"] == "sync.sh"
      and x["PreToolUse"][0]["hooks"][0]["command"] == "lint.sh" and x["PreToolUse"][1]["hooks"][0]["command"].startswith("'" + b + "'"))
sys.exit(0 if ok else 1)
PYEOF
grep -q '在 Codex 里输入 /hooks 重新信任一次' "$OUT/pos-py.txt" && echo "ok: Python 更新 Codex 后提醒重新信任" || { cat "$OUT/pos-py.txt"; echo "FAIL: 没提醒重新信任"; exit 1; }
pyhook pos-py --codex | grep -q '重新信任' && { echo "FAIL: 没改 Codex 也提醒了"; exit 1; } || echo "ok: Codex 已经是最新、没写时不提醒"

# Codex 的 PreToolUse 从一组变成两组：旧的 [我们的, 别人的] 更新后别人的组还在第 1 组（Codex 按位置记信任），
# 多出来的 request_user_input 组加在最后；再换一次程序位置也不变。两边逐字节一样
for H in two-sw two-py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config"
  printf '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "%s codex", "timeout": 5}]}, {"matcher": "Bash", "hooks": [{"type": "command", "command": "guard.sh"}]}]}}\n' "$OLD" > "$OUT/$H/.codex/hooks.json"
done
"$OUT/hook-check" apply "$OUT/two-sw" "$BIN" install >/dev/null
pyhook two-py --codex >/dev/null
same "Codex PreToolUse 一组变两组" two-sw two-py .codex/hooks.json
checktwo() {
"$PY" -I - "$1" "$2" <<'PYEOF'
import json, sys
home, b = sys.argv[1], sys.argv[2]
x = json.load(open(home + "/.codex/hooks.json"))["hooks"]["PreToolUse"]
ok = (len(x) == 4 and x[0]["hooks"][0]["command"].startswith("'" + b + "'") and "matcher" not in x[0]
      and x[1]["hooks"][0]["command"] == "guard.sh" and x[1]["matcher"] == "Bash"
      and x[3]["matcher"] == "request_user_input_async" and x[3]["hooks"][0]["timeout"] == 300
      and x[2]["matcher"] == "request_user_input" and x[2]["hooks"][0]["command"].startswith("'" + b + "'"))
sys.exit(0 if ok else 1)
PYEOF
}
checktwo "$OUT/two-sw" "$BIN" && echo "ok: Codex PreToolUse 更新后别人的组还在第 1 组，新的一组加在最后" || { cat "$OUT/two-sw/.codex/hooks.json"; echo "FAIL: 别人的组换了位置"; exit 1; }
BIN2="$OUT/Quota Island 2.app/Contents/MacOS/islandpals-hook"
mkdir -p "$(dirname "$BIN2")"; cp "$BIN" "$BIN2"
"$OUT/hook-check" apply "$OUT/two-sw" "$BIN2" install >/dev/null
HOME="$OUT/two-py" ISLANDPALS_HOOK_BIN="$BIN2" "$PY" -I "$ROOT/scripts/install_hooks.py" --codex >/dev/null
same "Codex PreToolUse 再换一次程序" two-sw two-py .codex/hooks.json
checktwo "$OUT/two-sw" "$BIN2" && echo "ok: 再换一次程序：三组的位置都不变" || { cat "$OUT/two-sw/.codex/hooks.json"; echo "FAIL: 再换一次后位置变了"; exit 1; }

# 断开的符号链接：两边都在链接指向的位置新建文件，链接本身不变，内容逐字节一样
for H in ln-sw ln-py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config" "$OUT/$H/dotfiles"
  ln -s ../dotfiles/settings.json "$OUT/$H/.claude/settings.json"
done
"$OUT/hook-check" apply "$OUT/ln-sw" "$BIN" install >/dev/null
pyhook ln-py >/dev/null
for H in ln-sw ln-py; do
  [ -L "$OUT/$H/.claude/settings.json" ] && [ "$(readlink "$OUT/$H/.claude/settings.json")" = ../dotfiles/settings.json ] \
    && [ -f "$OUT/$H/dotfiles/settings.json" ] && grep -q islandpals-hook "$OUT/$H/dotfiles/settings.json" \
    && echo "ok: 断开的链接（$H）：链接还在，指向的文件新建好了" || { echo "FAIL: 断开的链接（$H）"; ls -la "$OUT/$H/.claude"; exit 1; }
done
same "断开的链接" ln-sw ln-py dotfiles/settings.json
# 指向的文件夹不存在：Python 一个字都不写（Swift 的同一情况在 unit 里测）
mkdir -p "$OUT/lnx-py/.claude"
ln -s ../nowhere/settings.json "$OUT/lnx-py/.claude/settings.json"
pyhook lnx-py | grep -q '符号链接' && [ ! -e "$OUT/lnx-py/nowhere" ] && [ "$(readlink "$OUT/lnx-py/.claude/settings.json")" = ../nowhere/settings.json ] \
  && [ "$(ls -A "$OUT/lnx-py/.claude" | wc -l | tr -d ' ')" = 1 ] \
  && echo "ok: Python：链接指向的文件夹不存在时不建、不写" || { echo "FAIL: Python 处理断开的链接不对"; exit 1; }

# 移除 Codex：我们的组在别人前面时别人的组会挪位置，两边都提醒重新信任；我们的在后面时不提醒。两边结果逐字节一样
for H in rm-sw rm-py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config"
  printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "%s codex", "timeout": 5}]}, {"hooks": [{"type": "command", "command": "sync.sh"}]}]}}\n' "$BIN" > "$OUT/$H/.codex/hooks.json"
  printf '{"hooks": {"Stop": [{"matcher": "", "hooks": [{"type": "command", "command": "afplay x.aiff"}]}, {"matcher": "", "hooks": [{"type": "command", "command": "%s claude", "timeout": 5}]}]}}\n' "$BIN" > "$OUT/$H/.claude/settings.json"
done
"$OUT/hook-check" apply "$OUT/rm-sw" "$BIN" uninstall > "$OUT/rm-sw.txt"
pyhook rm-py --uninstall > "$OUT/rm-py.txt"
same "移除（我们的在前）" rm-sw rm-py .codex/hooks.json .claude/settings.json
grep -q 'codex: removed（别人的钩子换了位置）' "$OUT/rm-sw.txt" && ! grep -q 'claude: removed（' "$OUT/rm-sw.txt" \
  && echo "ok: Swift 移除 Codex：标出别人的钩子换了位置（Claude 不标）" || { cat "$OUT/rm-sw.txt"; echo "FAIL: Swift 没标出换了位置"; exit 1; }
grep -q '别人的 Codex 钩子换了位置：在 Codex 里输入 /hooks 重新信任一次' "$OUT/rm-py.txt" \
  && echo "ok: Python 移除 Codex：提醒重新信任" || { cat "$OUT/rm-py.txt"; echo "FAIL: Python 没提醒"; exit 1; }
"$PY" -I -c 'import json,sys; s=json.load(open(sys.argv[1]))["hooks"]["Stop"]; sys.exit(0 if s == [{"hooks": [{"type": "command", "command": "sync.sh"}]}] else 1)' "$OUT/rm-py/.codex/hooks.json" \
  && echo "ok: 移除后 Codex 只剩别人的组" || { echo "FAIL: 移除结果不对"; exit 1; }
for H in rm2-sw rm2-py; do
  mkdir -p "$OUT/$H/.claude" "$OUT/$H/.codex" "$OUT/$H/.gemini/config"
  printf '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "sync.sh"}]}, {"hooks": [{"type": "command", "command": "%s codex", "timeout": 5}]}]}}\n' "$BIN" > "$OUT/$H/.codex/hooks.json"
done
"$OUT/hook-check" apply "$OUT/rm2-sw" "$BIN" uninstall > "$OUT/rm2-sw.txt"
pyhook rm2-py --uninstall > "$OUT/rm2-py.txt"
same "移除（我们的在后）" rm2-sw rm2-py .codex/hooks.json
grep -q 'codex: removed$' "$OUT/rm2-sw.txt" && ! grep -q '重新信任' "$OUT/rm2-py.txt" \
  && echo "ok: 我们的组在最后：移除后别人的不动，两边都不提醒" || { cat "$OUT/rm2-sw.txt" "$OUT/rm2-py.txt"; echo "FAIL: 不该提醒"; exit 1; }

echo "ALL PASS"
