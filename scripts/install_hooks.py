#!/usr/bin/env python3
"""把 IslandPals 的钩子装进 Claude Code / Antigravity / Codex（先备份，只动自己那一组，可重复运行）。

用法：
  python3 -I scripts/install_hooks.py                 装 Claude 和 Antigravity
  python3 -I scripts/install_hooks.py --codex         另外也装 Codex（Codex 要你在 /hooks 或 设置 > Hooks 里信任一次）
  python3 -I scripts/install_hooks.py --uninstall     全部卸掉
  python3 -I scripts/install_hooks.py --status        看装了没有

钩子命令只是跑 ~/Applications/IslandPals.app 里的 islandpals-hook：它读那家钩子的 JSON，
摘几个小字段，经私有 socket 发给 App，任何情况下都 0 退出；App 没开时立刻返回。
"""
import json
import shlex
import shutil
import sys
from datetime import datetime
from pathlib import Path

HOME = Path.home()
HOOK_BIN = Path("/Applications/IslandPals.app/Contents/MacOS/islandpals-hook")
if not HOOK_BIN.exists():
    HOOK_BIN = HOME / "Applications" / "IslandPals.app" / "Contents" / "MacOS" / "islandpals-hook"
MARK = "islandpals-hook"

CLAUDE = HOME / ".claude" / "settings.json"
CODEX = HOME / ".codex" / "hooks.json"
AGY = HOME / ".gemini" / "config" / "hooks.json"
AGY_GROUP = "island-pals"

CLAUDE_EVENTS = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "Notification", "Elicitation",
                 "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "SessionEnd",
                 "TaskCompleted"]
# 需要等待用户在跨桌面小窗回复的事件给更长超时，普通事件保持 5 秒
INTERACTIVE_EVENTS = {"PermissionRequest", "Elicitation"}
CODEX_EVENTS = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "PreCompact", "SubagentStop", "Stop"]
AGY_EVENTS = ["PreInvocation", "Stop"]


def cmd(agent, event=None):
    parts = [str(HOOK_BIN), agent] + ([event] if event else [])
    return " ".join(shlex.quote(p) for p in parts)


def load(path):
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except ValueError:
        return None
    return data if isinstance(data, dict) else None


def save(path, data):
    if path.exists():
        bak = path.with_name(path.name + f".bak-islandpals-{datetime.now():%Y%m%d%H%M%S}")
        shutil.copy2(path, bak)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".islandpals-tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def strip_groups(groups):
    out = []
    for g in groups or []:
        hooks = [h for h in g.get("hooks", []) if MARK not in str(h.get("command", ""))]
        if hooks:
            out.append(dict(g, hooks=hooks))
    return out


def install_claude_like(path, agent, events, with_matcher, remove):
    data = load(path)
    if data is None:
        return f"跳过 {path}：不是合法的 JSON，没动它"
    if remove and not path.exists():
        return f"{path} 不存在，不用卸"
    hooks = data.setdefault("hooks", {})
    if not isinstance(hooks, dict):
        return f"跳过 {path}：hooks 不是对象，没动它"
    for ev in set(events) | {k for k in list(hooks.keys())}:
        groups = strip_groups(hooks.get(ev))
        if not remove and ev in events:
            if agent == "claude" and ev == "PreToolUse":
                # AskUserQuestion 专用交互钩子给 300 秒等待跨桌面回复，其余工具保持 5 秒快速返回
                groups.append({"matcher": "AskUserQuestion",
                               "hooks": [{"type": "command", "command": cmd(agent) + " --interactive", "timeout": 300}]})
                groups.append({"matcher": "",
                               "hooks": [{"type": "command", "command": cmd(agent), "timeout": 5}]})
            else:
                interactive = (agent == "claude" and ev in INTERACTIVE_EVENTS)
                timeout = 300 if interactive else 5
                command_str = cmd(agent) + (" --interactive" if interactive else "")
                g = {"hooks": [{"type": "command", "command": command_str, "timeout": timeout}]}
                if with_matcher:
                    g = {"matcher": "", **g}
                groups.append(g)
        if groups:
            hooks[ev] = groups
        else:
            hooks.pop(ev, None)
    if not hooks:
        data.pop("hooks", None)
    save(path, data)
    return f"{'卸掉' if remove else '装好'}了：{path}"


def install_agy(remove):
    data = load(AGY)
    if data is None:
        return f"跳过 {AGY}：不是合法的 JSON，没动它"
    if remove and AGY_GROUP not in data:
        return f"{AGY} 里没有 {AGY_GROUP}，不用卸"
    data.pop(AGY_GROUP, None)
    if not remove:
        data[AGY_GROUP] = {ev: [{"type": "command", "command": cmd("antigravity", ev), "timeout": 5}]
                           for ev in AGY_EVENTS}
    save(AGY, data)
    return f"{'卸掉' if remove else '装好'}了：{AGY}"


def status():
    def has(path):
        return path.exists() and MARK in path.read_text(encoding="utf-8", errors="ignore")
    print(f"钩子小工具 {'在' if HOOK_BIN.exists() else '不在'}：{HOOK_BIN}")
    for name, p in (("Claude", CLAUDE), ("Antigravity", AGY), ("Codex", CODEX)):
        print(f"{name:<12} {'已装' if has(p) else '没装'}  {p}")


def main(argv):
    if "--status" in argv:
        status()
        return
    remove = "--uninstall" in argv
    if not remove and not HOOK_BIN.exists():
        print(f"先装 App（scripts/build.sh --install），找不到 {HOOK_BIN}")
        sys.exit(1)
    print(install_claude_like(CLAUDE, "claude", CLAUDE_EVENTS, True, remove))
    print(install_agy(remove))
    if "--codex" in argv or remove:
        print(install_claude_like(CODEX, "codex", CODEX_EVENTS, False, remove))
        if not remove:
            print("  → Codex 要你信任一次新钩子：命令行里输入 /hooks，桌面版在 设置 > Hooks。")


if __name__ == "__main__":
    main(sys.argv[1:])
