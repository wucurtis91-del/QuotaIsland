#!/usr/bin/env python3
"""把 IslandPals（QuotaIsland）的钩子装进 Claude Code / Antigravity / Codex（先备份，只动自己那几条，可重复运行）。

用法：
  python3 -I scripts/install_hooks.py                 装 Claude 和 Antigravity
  python3 -I scripts/install_hooks.py --codex         另外也装 Codex（装完或更新后都要在 /hooks 或 设置 > Hooks 里重新信任一次）
  python3 -I scripts/install_hooks.py --uninstall     全部卸掉
  python3 -I scripts/install_hooks.py --status        看装了没有、是不是最新

App 设置页「AI › 接入」做的是同一件事（Sources/IslandPals/App/HookInstaller.swift），
两边写出的文件逐字节一致，可以互换着用（Tools/hook-check/run.sh 会对比）。改这里的规格时两边一起改。

钩子命令只是跑 App 里的 islandpals-hook：它读那家钩子的 JSON，摘几个小字段，经私有 socket 发给 App，
任何情况下都 0 退出；App 没开时立刻返回。
环境变量 ISLANDPALS_HOOK_BIN 可以指定钩子程序的路径（检查脚本用它在临时文件夹里测）。

规则：写之前把原文件备份成 <文件名>.bak-islandpals-年月日时分秒；只增删命令里带 islandpals-hook 的条目，
别人的条目原样保留，事件里原来有我们的组时新组放回原来的位置（Codex 按位置记信任）；先写临时文件再改名；
配置文件是符号链接时一路跟到最后真正的文件再写，链接本身不动（那个文件所在的文件夹不存在或链接绕圈时不写）；
文件不是合法 JSON、hooks 不是对象时不动它；已经是最新的就不写。
"""
import copy
import json
import os
import shlex
import shutil
import stat
import sys
from datetime import datetime
from pathlib import Path

HOME = Path.home()
MARK = "islandpals-hook"


def find_hook_bin():
    env = os.environ.get("ISLANDPALS_HOOK_BIN")
    if env:
        return Path(env)
    p = Path("/Applications/IslandPals.app/Contents/MacOS/islandpals-hook")
    if p.exists():
        return p
    return HOME / "Applications" / "IslandPals.app" / "Contents" / "MacOS" / "islandpals-hook"


HOOK_BIN = find_hook_bin()

CONFIGS = {
    "claude": HOME / ".claude" / "settings.json",
    "codex": HOME / ".codex" / "hooks.json",
    "antigravity": HOME / ".gemini" / "config" / "hooks.json",
}
NAMES = {"claude": "Claude", "codex": "Codex", "antigravity": "Antigravity"}
AGY_GROUP = "island-pals"
EVENTS = {
    "claude": ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "Notification", "Elicitation",
               "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "SessionEnd",
               "TaskCompleted", "Interrupt"],
    "codex": ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "PreCompact", "SubagentStop", "Stop"],
    "antigravity": [],
}


class ConfigError(Exception):
    pass


# ---------- 要写的内容 ----------

def cmd(bin_path, *args, interactive=False):
    words = [shlex.quote(str(p)) for p in (bin_path, *args)]
    if interactive:
        words.append("--interactive")
    return " ".join(words)


def hook(command, timeout):
    return {"type": "command", "command": command, "timeout": timeout}


def spec_groups(agent, ev, b):
    if agent == "claude":
        if ev == "PreToolUse":
            # AskUserQuestion 要等你在岛上回答，给 300 秒；其余工具 5 秒快速返回
            return [{"matcher": "AskUserQuestion", "hooks": [hook(cmd(b, "claude", interactive=True), 300)]},
                    {"matcher": "", "hooks": [hook(cmd(b, "claude"), 5)]}]
        if ev in ("PermissionRequest", "Elicitation"):
            return [{"matcher": "", "hooks": [hook(cmd(b, "claude", interactive=True), 300)]}]
        return [{"matcher": "", "hooks": [hook(cmd(b, "claude"), 5)]}]
    # Codex 的组不带 matcher（两组提问除外）
    if ev == "PermissionRequest":
        return [{"hooks": [hook(cmd(b, "codex", interactive=True), 300)]}]
    if ev == "PreToolUse":
        # Plan 模式的提问要等你在岛上回答；新的一组放后面，原来那组的位置不变（Codex 按位置记信任）
        return [{"hooks": [hook(cmd(b, "codex"), 5)]},
                {"matcher": "request_user_input", "hooks": [hook(cmd(b, "codex", interactive=True), 300)]},
                {"matcher": "request_user_input_async", "hooks": [hook(cmd(b, "codex", interactive=True), 300)]}]
    return [{"hooks": [hook(cmd(b, "codex"), 5)]}]


def agy_group(b):
    return {
        "PreInvocation": [hook(cmd(b, "antigravity", "PreInvocation"), 5)],
        "Stop": [hook(cmd(b, "antigravity", "Stop"), 5)],
        # 所有工具都可播动作，只有 ask_question 等你在岛上回答，run_command 只在 Antigravity 自己本来就要问你时才等，Turbo 下只是通知（不拦）
        "PreToolUse": [{"matcher": ".*",
                        "hooks": [hook(cmd(b, "antigravity", "PreToolUse", interactive=True), 300)]}],
    }


# ---------- 纯变换 ----------

def is_ours(h):
    return isinstance(h, dict) and isinstance(h.get("command"), str) and MARK in h["command"]


def strip_groups(groups):
    """去掉我们的钩子；只剩我们的组整个去掉，别人的组和看不懂的东西原样保留；混在一组时只去掉我们那条。
    返回 (剩下的组, 有没有去掉, 每个整组去掉的组在剩下的列表里该插回的位置)。"""
    out, removed, slots = [], False, []
    for g in groups:
        if isinstance(g, dict) and isinstance(g.get("hooks"), list):
            rest = [h for h in g["hooks"] if not is_ours(h)]
            if len(rest) != len(g["hooks"]):
                removed = True
                if rest:
                    out.append(dict(g, hooks=rest))
                else:
                    slots.append(len(out))
                continue
        out.append(g)
    return out, removed, slots


def place(spec, groups, slots):
    """新组放回原来那些组的位置（第 i 组插在 slots[i] + i），多出来的加在最后。和 HookTransform.place 一样。"""
    out = list(groups)
    for i, g in enumerate(spec):
        if i < len(slots):
            out.insert(min(len(out), slots[i] + i), g)
        else:
            out.append(g)
    return out


def apply(agent, data, b, remove):
    """返回 (新数据, 有没有改)。会直接改 data，要留原样的话先复制。"""
    if not isinstance(data, dict):
        raise ConfigError("最外层不是对象")
    if agent == "antigravity":
        if remove:
            had = AGY_GROUP in data
            data.pop(AGY_GROUP, None)
            return data, had
        data[AGY_GROUP] = agy_group(b)      # 已有就原位替换整组
        return data, True

    had = "hooks" in data
    hooks = data.get("hooks", {})
    if not isinstance(hooks, dict):
        raise ConfigError("hooks 不是对象")
    events = EVENTS[agent]
    if not remove:
        for ev in events:
            if ev in hooks and not isinstance(hooks[ev], list):
                raise ConfigError(f"hooks.{ev} 不是数组")
    removed_any = False
    keys = list(hooks) + ([] if remove else [ev for ev in events if ev not in hooks])
    for ev in keys:
        groups, removed, slots = [], False, []
        if ev in hooks:
            if not isinstance(hooks[ev], list):
                continue                     # 不是数组的别人的事件，原样不动
            groups, removed, slots = strip_groups(hooks[ev])
        if not remove and ev in events:
            # 新的组一个个放回我们原来那些组的位置，多出来的加在最后：别人的组位置都不变（Codex 按位置记信任）
            groups = place(spec_groups(agent, ev, b), groups, slots)
        removed_any = removed_any or removed
        if groups:
            hooks[ev] = groups
        elif removed:
            del hooks[ev]                    # 只因为去掉了我们的才变空，才删这个事件
    if hooks:
        data["hooks"] = hooks
    elif had and removed_any:
        del data["hooks"]
    return data, (not remove) or removed_any


def canon(v):
    if isinstance(v, dict):
        return {k: canon(x) for k, x in v.items()}
    if isinstance(v, list):
        return [canon(x) for x in v]
    if isinstance(v, float) and v.is_integer() and abs(v) < 2 ** 53:
        return int(v)
    return v


def canon_str(v):
    return json.dumps(canon(v), sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def our_entries(agent, data):
    if agent == "antigravity":
        return [canon_str(data[AGY_GROUP])] if AGY_GROUP in data else []
    hooks = data.get("hooks")
    if not isinstance(hooks, dict):
        return []
    out = []
    for ev, groups in hooks.items():
        for g in groups if isinstance(groups, list) else []:
            if not isinstance(g, dict):
                continue
            matcher = canon_str(g["matcher"]) if "matcher" in g else "-"
            for h in g["hooks"] if isinstance(g.get("hooks"), list) else []:
                if is_ours(h):
                    out.append(f"{json.dumps(ev, ensure_ascii=False)} {matcher} {canon_str(h)}")
    return out


def foreign_positions(data):
    """每个事件里别人的钩子在哪：(组号, 组内序号)；看不懂的组记 (组号, -1)。和 HookTransform.foreignPositions 一样。"""
    hooks = data.get("hooks") if isinstance(data, dict) else None
    if not isinstance(hooks, dict):
        return {}
    out = {}
    for ev, groups in hooks.items():
        if not isinstance(groups, list):
            continue
        pos = []
        for gi, g in enumerate(groups):
            hs = g.get("hooks") if isinstance(g, dict) else None
            if isinstance(hs, list):
                pos += [(gi, hi) for hi, h in enumerate(hs) if not is_ours(h)]
            else:
                pos.append((gi, -1))
        out[ev] = pos
    return out


def foreign_moved(before, after):
    """改动前后别人的钩子有没有换位置（Codex 的信任按「事件:组号:组内序号」记）。"""
    a, b = foreign_positions(before), foreign_positions(after)
    return any(pos and b.get(ev) != pos for ev, pos in a.items())


def first_word(command):
    try:
        words = shlex.split(command)
    except ValueError:
        words = command.split()
    return words[0] if words else ""


def hook_binaries(agent, data):
    commands = []

    def walk(v):
        if isinstance(v, dict):
            c = v.get("command")
            if isinstance(c, str) and MARK in c:
                commands.append(c)
            for x in v.values():
                walk(x)
        elif isinstance(v, list):
            for x in v:
                walk(x)

    if agent == "antigravity":
        if AGY_GROUP in data:
            walk(data[AGY_GROUP])
    elif isinstance(data.get("hooks"), dict):
        for groups in data["hooks"].values():
            for g in groups if isinstance(groups, list) else []:
                hs = g.get("hooks") if isinstance(g, dict) else None
                for h in hs if isinstance(hs, list) else []:
                    if is_ours(h):
                        walk(h)
    out = []
    for c in commands:
        w = first_word(c)
        if w not in out:
            out.append(w)
    return out


def state(agent, data, b):
    """data 为 None 表示文件不存在。返回 current / outdated / not_installed / invalid:<原因>。"""
    if data is None:
        return "not_installed"
    try:
        apply(agent, copy.deepcopy(data), b, False)
    except ConfigError as e:
        return f"invalid:{e}"
    actual = our_entries(agent, data)
    if not actual:
        return "not_installed"
    expected = our_entries(agent, apply(agent, {}, b, False)[0])
    return "current" if sorted(actual) == sorted(expected) else "outdated"


# ---------- 读写文件 ----------

def _reject_constant(name):
    raise ValueError(f"不支持 {name}")


BROKEN_LINK = "是符号链接，但它指向的文件夹不存在（或者链接绕圈了）"


def link_target(path):
    """真正要读写的文件：不是符号链接就是它自己；是链接就一路跟下去（相对路径按链接所在的文件夹算），最多 32 层。
    返回 None：链接绕圈 / 太长，或者跟到最后那个文件所在的文件夹不存在。和 HookInstaller.linkTarget 一样。"""
    cur = str(path)
    for hop in range(33):
        try:
            is_link = stat.S_ISLNK(os.lstat(cur).st_mode)
        except OSError:
            is_link = False
        if not is_link:
            if hop == 0:
                return Path(cur)
            return Path(cur) if os.path.isdir(os.path.dirname(cur)) else None
        if hop == 32:
            return None
        try:
            dest = os.readlink(cur)
        except OSError:
            return None
        if not dest:
            return None
        cur = dest if dest.startswith("/") else os.path.join(os.path.dirname(cur), dest)
    return None


def read(path):
    """返回 ("missing", None) / ("invalid", 原因) / ("ok", 数据)。"""
    target = link_target(path)
    if target is None:
        return "invalid", BROKEN_LINK
    if not target.exists():
        return "missing", None
    try:
        text = target.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        return "invalid", "不是合法的 JSON"
    except OSError:
        return "invalid", "读不出来"
    try:
        data = json.loads(text, parse_constant=_reject_constant)
        json.dumps(data, ensure_ascii=False).encode("utf-8")   # 单独的代理字符写不回 UTF-8
    except ValueError:
        return "invalid", "不是合法的 JSON"
    if not isinstance(data, dict):
        return "invalid", "最外层不是对象"
    return "ok", data


def backup_path(target):
    base = target.name + f".bak-islandpals-{datetime.now():%Y%m%d%H%M%S}"
    p, n = target.with_name(base), 2
    while p.exists():
        p, n = target.with_name(f"{base}-{n}"), n + 1
    return p


def save(path, data):
    """先备份再原子写入，保留原文件权限；符号链接写到最后真正的文件（链接本身不动）。返回备份路径或 None。
    那个文件所在的文件夹不存在时不建、不写（抛 ConfigError）。"""
    target = link_target(path)
    if target is None or not target.parent.is_dir():
        raise ConfigError(BROKEN_LINK)
    backup = None
    if target.exists():
        backup = backup_path(target)
        shutil.copy2(target, backup)
    tmp = target.with_name(target.name + ".islandpals-tmp")
    try:
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        if target.exists():
            shutil.copymode(target, tmp)
        os.replace(tmp, target)
    finally:
        if tmp.exists():
            tmp.unlink()
    return backup


def install(agent):
    path = CONFIGS[agent]
    if not path.parent.is_dir():
        return f"{NAMES[agent]}：没装这个软件（没有 {path.parent}），跳过"
    kind, data = read(path)
    if kind == "invalid":
        return f"跳过 {path}：{data}，没动它"
    st = state(agent, data, HOOK_BIN)
    if st == "current":
        return f"已经是最新的，没改：{path}"
    if st.startswith("invalid:"):
        return f"跳过 {path}：{st[8:]}，没动它"
    new, _ = apply(agent, data if data is not None else {}, HOOK_BIN, False)
    try:
        backup = save(path, new)
    except ConfigError as e:
        return f"跳过 {path}：{e}，没动它"
    note = f"（原文件备份在 {backup.name}）" if backup else ""
    msg = f"{'更新' if st == 'outdated' else '装好'}了：{path}{note}"
    if agent == "codex":
        # 钩子的内容或位置一变，Codex 就要重新信任才会调用
        msg += "\n  → 在 Codex 里输入 /hooks 重新信任一次（桌面版在 设置 › Hooks）"
    return msg


def uninstall(agent):
    path = CONFIGS[agent]
    kind, data = read(path)
    if kind == "missing":
        return f"{path} 不存在，不用卸"
    if kind == "invalid":
        return f"跳过 {path}：{data}，没动它"
    before = copy.deepcopy(data)
    try:
        new, changed = apply(agent, data, HOOK_BIN, True)
    except ConfigError as e:
        return f"跳过 {path}：{e}，没动它"
    if not changed:
        return f"{path} 里没有我们的钩子，不用卸"
    try:
        backup = save(path, new)
    except ConfigError as e:
        return f"跳过 {path}：{e}，没动它"
    note = f"（原文件备份在 {backup.name}）" if backup else ""
    msg = f"卸掉了：{path}{note}"
    if agent == "codex" and foreign_moved(before, new):
        # 去掉我们的组以后别人的钩子换了位置，Codex 不认原来的信任了
        msg += "\n  → 别人的 Codex 钩子换了位置：在 Codex 里输入 /hooks 重新信任一次（桌面版在 设置 › Hooks）"
    return msg


def status():
    print(f"钩子程序 {'在' if HOOK_BIN.exists() else '不在'}：{HOOK_BIN}")
    words = {"current": "已装，是最新的", "outdated": "已装，需要更新（再运行一次安装）", "not_installed": "没装"}
    for agent in ("claude", "antigravity", "codex"):
        path = CONFIGS[agent]
        bins = []
        if not path.parent.is_dir():
            word = "没装这个软件"
        else:
            kind, data = read(path)
            if kind == "invalid":
                word = f"配置文件有误（{data}）"
            else:
                st = state(agent, data, HOOK_BIN)
                word = words.get(st, f"配置文件有误（{st[8:]}）")
                bins = hook_binaries(agent, data) if data is not None else []
        print(f"{NAMES[agent]:<12} {word}  {path}")
        for b in bins:
            if b != str(HOOK_BIN):
                print(f"{'':<12} 钩子指向另一份程序：{b}")


USAGE = """用法：python3 -I scripts/install_hooks.py [--codex | --status | --uninstall]
  （不带参数）  装 Claude Code 和 Antigravity 的钩子
  --codex       另外装 Codex（装完或更新后要在 Codex 里重新信任一次）
  --status      只看装了没有，不改文件
  --uninstall   卸掉全部钩子"""


def main(argv):
    unknown = [a for a in argv if a not in ("--codex", "--status", "--uninstall")]
    if unknown:
        # 任何不认识的参数（包括 -h、--help）都只打印用法，不动配置文件
        print(USAGE)
        sys.exit(0 if any(a in ("-h", "--help") for a in unknown) else 2)
    if "--status" in argv:
        status()
        return
    remove = "--uninstall" in argv
    if not remove and not HOOK_BIN.exists():
        print(f"先装 App（scripts/build.sh --install），找不到 {HOOK_BIN}")
        sys.exit(1)
    agents = ["claude", "antigravity"] + (["codex"] if "--codex" in argv or remove else [])
    for agent in agents:
        print(uninstall(agent) if remove else install(agent))


if __name__ == "__main__":
    main(sys.argv[1:])
