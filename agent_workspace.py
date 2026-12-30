#!/usr/bin/env python3
"""Unified live task list, explicit session identities and project launcher."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time

AGENTS = {"Claude": "claude", "Pi": "pi", "Codex": "codex",
          "OpenCode": "opencode", "ZCode": "zcode", "Kimi Code": "kimi"}
FIELDS = ("pane_id", "session_id", "window_id", "pane_dead", "pane_current_command",
          "@agent_status", "@agent_unread", "@op_question_pending", "@agent_started_at",
          "@agent_updated_at", "@agent_summary", "pane_current_path", "@agent_kind",
          "@agent_session_id", "@claude_session_id", "@agent_resume_pid")


def tmux(*args, check=True):
    return subprocess.run(["tmux", *args], text=True, capture_output=True, check=check).stdout.rstrip("\n")


def number(value):
    return int(value) if value.isdecimal() else 0


def panes():
    # Retrieve text fields separately: neither paths nor summaries are delimiter-safe.
    ids = tmux("list-panes", "-a", "-F", "#{pane_id}", check=False).splitlines()
    rows = []
    for pane in ids:
        if not pane.startswith("%") or not pane[1:].isdigit():
            continue
        core = tmux("display-message", "-p", "-t", pane, "\t".join("#{"+f+"}" for f in FIELDS[:10]), check=False)
        # Preserve empty trailing options.
        cols = core.split("\t")
        if len(cols) > 10 or not cols or cols[0] != pane:
            continue
        cols += [""] * (10-len(cols))
        extra = [tmux("display-message", "-p", "-t", pane, "#{"+f+"}", check=False) for f in FIELDS[10:]]
        row = dict(zip(FIELDS, cols+extra))
        if row["pane_dead"] == "1":
            continue
        rows.append(row)
    return rows


def active_match(agent, sid, rows=None):
    matches = []
    for row in panes() if rows is None else rows:
        if row["pane_dead"] == "1":
            continue
        command = row["pane_current_command"]
        # A shell or unrelated process is not evidence of an active agent.
        # Claude and Pi hooks identify their native sessions; explicit resume registers others.
        kind = row["@agent_kind"] or ("Claude" if row["@claude_session_id"] else "")
        native = row["@agent_session_id"] or (row["@claude_session_id"] if kind == "Claude" else "")
        registered = row.get("@agent_resume_pid", "")
        # A wrapper registers its own lifetime. Native hooks are trusted only
        # while a matching agent foreground command is visible, not a shell.
        wrapper_alive = False
        if registered.isdecimal():
            try:
                os.kill(int(registered), 0)
                wrapper_alive = True
            except OSError:
                pass
        if kind == agent and native == sid and (wrapper_alive or command == AGENTS[agent]):
            matches.append(row)
    if len(matches) > 1:
        raise RuntimeError("Session has several live panes; select one in Agent Inbox or pane navigator")
    return matches[0] if matches else None


def focus(row):
    tmux("switch-client", "-t", row["session_id"])
    tmux("select-window", "-t", row["window_id"])
    tmux("select-pane", "-t", row["pane_id"])


def tasks(rows=None, now=None):
    now = time.time() if now is None else now
    result = []
    for row in panes() if rows is None else rows:
        status = row["@agent_status"]
        if row.get("pane_dead") == "1" or status not in ("running", "input", "failed", "done"):
            continue
        started, updated = number(row["@agent_started_at"]), number(row["@agent_updated_at"])
        result.append(dict(pane=row["pane_id"], agent=row["@agent_kind"] or row["pane_current_command"],
                           status=status, unread=row["@agent_unread"]=="1",
                           pending=row["@op_question_pending"]=="1",
                           elapsed_seconds=max(0, int((now if status in ("running","input") else updated)-started)) if started and updated else None,
                           updated_at=updated or None, project=Path(row["pane_current_path"]).name,
                           summary=row["@agent_summary"]))
    priority = {"input":0,"failed":1,"running":2,"done":3}
    return sorted(result, key=lambda x:(priority[x["status"]], -(x["updated_at"] or 0)))


def safe(value):
    return "".join(c if c.isprintable() else " " for c in value)


def task_list(mode):
    for t in tasks():
        if mode == "pending" and not (t["pending"] or t["unread"]):
            continue
        if mode == "running" and t["status"] != "running":
            continue
        if mode == "finished" and t["status"] not in ("done","failed"):
            continue
        elapsed = "-" if t["elapsed_seconds"] is None else f'{t["elapsed_seconds"]//60}m{t["elapsed_seconds"]%60:02}s'
        print("\t".join([t["pane"], safe(t["agent"]), t["status"].upper(), elapsed,
                         safe(t["project"]), safe(t["summary"])]))


def choose(rows, *args):
    p = subprocess.run(["fzf","--layout=reverse","--border=rounded",*args],
                       input="\n".join(rows)+"\n", text=True, stdout=subprocess.PIPE)
    return p.stdout.rstrip("\n") if p.returncode == 0 else ""


def inbox():
    script = shlex.join([sys.executable, str(Path(__file__).resolve())])
    command = f"{script} --list-tasks all"
    p = subprocess.run(["fzf","--layout=reverse","--border=rounded","--delimiter=\t","--with-nth=2..",
        "--header=AGENT     STATE     ELAPSED     PROJECT     SUMMARY | Alt-1 pending Alt-2 running Alt-3 finished Alt-0 all",
        f"--bind=ctrl-r:reload({command}),alt-1:reload({script} --list-tasks pending),alt-2:reload({script} --list-tasks running),alt-3:reload({script} --list-tasks finished),alt-0:reload({command})"],
        env={**os.environ,"FZF_DEFAULT_COMMAND":command}, text=True, stdout=subprocess.PIPE)
    if p.returncode == 0 and p.stdout:
        pane = p.stdout.split("\t",1)[0]
        for row in panes():
            if row["pane_id"] == pane:
                focus(row)
                return


def presets():
    path = Path(os.environ.get("AGENT_PANE_PRESETS", Path(os.environ.get("XDG_CONFIG_HOME",Path.home()/".config"))/"agent-pane/launcher.json"))
    if not path.exists():
        return [{"name": name, "agent": name, "args": []} for name in AGENTS]
    value = json.loads(path.read_text())
    if not isinstance(value, list):
        raise ValueError("Launcher config must be a JSON array")
    for p in value:
        if (not isinstance(p, dict) or p.get("agent") not in AGENTS or not isinstance(p.get("name"),str)
                or not isinstance(p.get("args",[]),list) or not all(isinstance(a,str) and "\x00" not in a for a in p.get("args",[]))):
            raise ValueError("Invalid launcher preset")
    return value


def projects():
    roots = os.environ.get("AGENT_PANE_PROJECT_ROOTS", str(Path.home()/"Workspace")).split(os.pathsep)
    current = Path.cwd()
    found = {str(current)}
    for root in roots:
        root = Path(root).expanduser()
        if root.is_dir():
            found.add(str(root.resolve()))
            for child in root.iterdir():
                if child.is_dir() and not child.name.startswith("."):
                    found.add(str(child.resolve()))
    return sorted(found)


def launch():
    dirs = projects()
    selected = choose([f"{i}\t{safe(d)}" for i,d in enumerate(dirs)], "--delimiter=\t","--with-nth=2..","--prompt=Project> ")
    if not selected:
        return
    cwd = dirs[int(selected.split("\t",1)[0])]
    options = [p for p in presets() if shutil.which(AGENTS[p["agent"]])]
    if not options:
        raise RuntimeError("No supported agent CLI found")
    selected = choose([f'{i}\t{safe(p["name"])}   {safe(shlex.join(p.get("args",[])))}' for i,p in enumerate(options)],
                      "--delimiter=\t","--with-nth=2..","--prompt=Agent / preset> ")
    if not selected:
        return
    preset = options[int(selected.split("\t",1)[0])]
    target = choose(["window","right","below"], "--prompt=Open in> ")
    if not target:
        return
    worktree = choose(["Use existing directory","Create Git worktree"], "--prompt=Checkout> ")
    if not worktree:
        return
    if worktree == "Create Git worktree":
        dest = Path(input("New worktree absolute path: ")).expanduser()
        branch = input("New branch name: ").strip()
        if not dest.is_absolute() or dest.exists() or not branch:
            raise ValueError("Use an unused absolute path and a new branch")
        subprocess.run(["git","check-ref-format","--branch",branch],check=True)
        if input(f"Create {dest} on new branch {branch}? [y/N] ").lower() != "y":
            return
        subprocess.run(["git","-C",cwd,"worktree","add","-b",branch,"--",str(dest)],check=True)
        cwd = str(dest)
    argv = [AGENTS[preset["agent"]], *preset.get("args",[])]
    origin = os.environ.get("TMUX_ORIGIN_PANE","")
    if not origin:
        raise RuntimeError("Missing origin pane")
    args = ["new-window","-t",tmux("display-message","-p","-t",origin,"#{session_id}")+":","-c",cwd,"-n",argv[0]] if target=="window" else ["split-window","-h" if target=="right" else "-v","-t",origin,"-c",cwd]
    # Multi-argument tmux shell-command runs directly, not through the shell.
    tmux(*args,"env",*argv)


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--inbox",action="store_true")
    parser.add_argument("--json",action="store_true")
    parser.add_argument("--list-tasks",choices=["all","pending","running","finished"])
    parser.add_argument("--launch",action="store_true")
    args=parser.parse_args()
    if args.list_tasks: task_list(args.list_tasks)
    elif args.json: print(json.dumps(tasks(),ensure_ascii=False))
    elif args.launch: launch()
    else: inbox()

if __name__=="__main__":
    try: main()
    except (OSError,ValueError,RuntimeError,subprocess.CalledProcessError) as e:
        print(str(e),file=sys.stderr)
        if sys.stderr.isatty() and not any(a in sys.argv for a in ("--json","--list-tasks")):
            input("Press Enter to close...")
        sys.exit(1)
