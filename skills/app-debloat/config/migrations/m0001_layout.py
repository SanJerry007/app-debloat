"""Schema 0 to 1: adopt layout.json.

The companion's top level becomes the skeleton: per-app folders, the evaluation and the research
move under data/. Inside each app folder, files are sorted by rule into the nodes of layouts/v1.json:
the current built script and launchers go to build/, earlier builds `<id>-debloat.vNNN.ps1` to
releases/vNNN.ps1, round reports and sweep tables to reports/, inventories, diffs and elevated
bundles kept at the folder root to snapshots/, and a screenshots/ folder becomes screens/. A loose
file directly under apps/ belongs to no app and goes to batches/. Ledger anchors whose `path` or
`snapshot` names a moved file are rewritten to the new relative path; nothing else is rewritten.

Any file no rule covers stops the plan. The companion must be a clean Git working tree; --apply moves
with git, stages, never commits, and prints the undo command.

    python m0001_layout.py [--companion DIR] [--apply]
"""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

APP = re.compile(r"[a-z0-9][a-z0-9-]*")
APP_FILES = {"ledger.jsonl", "analysis.md", "plan.md", "manifest.json", "hooks.ps1", "verification.md"}
APP_DIRS = {"build", "releases", "reports", "snapshots", "triage", "screens", "scratch"}
ROOT_FILES = {"README.md", ".gitignore", ".gitattributes", ".companion", ".skill-config.json"}
RELEASE = re.compile(r"[a-z0-9-]+-debloat\.(v[0-9]+)\.ps1")
BUILD = re.compile(r"[a-z0-9-]+-debloat\.ps1|[^/]+\.cmd")
REPORT = re.compile(r"[a-z0-9][a-z0-9-]*-(report|sweep)\.(md|jsonl)")
CAPTURE = re.compile(r"(inv|diff)-[A-Za-z0-9._-]+\.(json|jsonl|txt)")


def in_app(parts):
    """The new path inside an app folder for an old one, or None when no rule covers it."""
    head, rest = parts[0], parts[1:]
    if not rest:
        if head in APP_FILES:
            return head
        m = RELEASE.fullmatch(head)
        if m:
            return "releases/%s.ps1" % m.group(1)
        if BUILD.fullmatch(head):
            return "build/" + head
        if REPORT.fullmatch(head) or CAPTURE.fullmatch(head):
            return ("reports/" if REPORT.fullmatch(head) else "snapshots/") + head
        return None
    if head in APP_DIRS:
        return "/".join(parts)
    if head == "screenshots":
        return "/".join(["screens"] + rest)
    if head.startswith("elevated"):
        return "/".join(["snapshots"] + parts)
    return None


def target(rel):
    parts = rel.split("/")
    if len(parts) == 1:
        return rel if rel in ROOT_FILES else None
    top = parts[0]
    if top in ("eval", "research"):
        return "data/" + rel
    if top != "apps":
        return None
    if len(parts) == 2:
        return "data/batches/" + parts[1]
    if not APP.fullmatch(parts[1]):
        return None
    inner = in_app(parts[2:])
    return None if inner is None else "data/apps/%s/%s" % (parts[1], inner)


def git(root, *args):
    p = subprocess.run(["git", "-c", "core.quotepath=off", *args], cwd=str(root), capture_output=True,
                       text=True, encoding="utf-8")
    if p.returncode:
        raise SystemExit("git %s failed: %s" % (args[0], (p.stderr or p.stdout).strip()))
    return p.stdout


def anchor_rewrites(moves):
    """{app: [(old, new, is_dir)]}: relocations inside each app folder that an anchor may name."""
    out = {}
    for old, new in moves:
        o, n = old.split("/"), new.split("/")
        if o[0] != "apps" or len(o) < 3:
            continue
        app, old_in, new_in = o[1], o[2:], n[3:]
        if old_in == new_in:
            continue
        if len(old_in) == 1:
            out.setdefault(app, set()).add((old_in[0], "/".join(new_in), False))
        else:
            # A moved folder: one prefix rule, so an anchor with a wildcard inside it follows too.
            prefix = "/".join(new_in[:len(new_in) - len(old_in) + 1])
            out.setdefault(app, set()).add((old_in[0], prefix, True))
    return {k: sorted(v) for k, v in out.items()}


def rewrite_ledger(text, rules):
    count = 0
    for old, new, is_dir in rules:
        sep = r"(?:/|\\\\)"
        tail = r"(?=%s)" % sep if is_dir else r'(?=")'
        pattern = re.compile(r'("(?:path|snapshot)"\s*:\s*")' + re.escape(old) + tail)
        text, n = pattern.subn(lambda m: m.group(1) + new, text)
        count += n
    return text, count


def plan(root):
    files = [f for f in git(root, "ls-files", "-z").split("\0") if f]
    status = git(root, "status", "--porcelain", "--ignored", "--untracked-files=all")
    moves, unmapped = [], []
    for rel in files:
        new = target(rel)
        if new is None:
            unmapped.append(rel)
        elif new != rel:
            moves.append((rel, new))
    dests = [n for _, n in moves]
    clashes = sorted({d for d in dests if dests.count(d) > 1} | {n for _, n in moves if n in files})
    return files, moves, unmapped, clashes, status


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--companion", help="the companion root (default: resolved through fleet_guards)")
    ap.add_argument("--apply", action="store_true")
    a = ap.parse_args(argv)
    if a.companion:
        root = Path(a.companion).resolve()
    else:
        try:
            from fleet_guards.runtime import layout
        except ImportError:
            raise SystemExit('fleet_guards is missing: pip install -e "$(git config --get fleet.guards)"')
        repo = Path(__file__).resolve().parents[4]
        root = layout(source_root=repo).companion_root()
    print("companion %s" % root)
    if (root / ".skill-config.json").exists():
        print("companion already carries a stamp; nothing to migrate")
        return 0
    files, moves, unmapped, clashes, status = plan(root)
    groups = {}
    for _, new in moves:
        parts = new.split("/")
        key = "data/apps/<app>/" + parts[3] if parts[1] == "apps" and len(parts) > 4 else "/".join(parts[:2])
        groups[key] = groups.get(key, 0) + 1
    print("tracked files: %d, moves: %d, unchanged: %d" % (len(files), len(moves), len(files) - len(moves)))
    for key in sorted(groups):
        print("  move -> %-40s %d" % (key, groups[key]))
    rules = anchor_rewrites(moves)
    ledgers = {}
    for app, r in rules.items():
        path = root / "apps" / app / "ledger.jsonl"
        if path.is_file():
            text = path.read_bytes().decode("utf-8")
            new_text, n = rewrite_ledger(text, r)
            if n:
                ledgers[app] = (new_text, n)
    for app, (_, n) in sorted(ledgers.items()):
        print("  rewrite anchors in data/apps/%s/ledger.jsonl: %d" % (app, n))
    for rel in unmapped:
        print("UNMAPPED: %s" % rel)
    for rel in clashes:
        print("CLASH: %s" % rel)
    if status.strip():
        print("REFUSED: the companion has uncommitted, untracked or ignored files; commit or remove them first")
    if unmapped or clashes or status.strip():
        return 1
    if not a.apply:
        print("dry run; rerun with --apply to move in place")
        return 0
    for old, new in moves:
        (root / new).parent.mkdir(parents=True, exist_ok=True)
        os.replace(root / old, root / new)
    for app, (text, _) in ledgers.items():
        new = root / "data" / "apps" / app / "ledger.jsonl"
        new.write_bytes(text.encode("utf-8"))
    for top in ("apps", "eval", "research"):
        for d, _, _ in sorted(os.walk(root / top), key=lambda w: -len(w[0])):
            if not os.listdir(d):
                os.rmdir(d)
    git(root, "add", "-A", "--", ".")
    print("staged; run companion_readme for the README, .gitignore, .companion and stamp, then commit")
    print("undo before the commit: git -C %s reset -q --hard HEAD && git -C %s clean -fdq -- data" % (root, root))
    return 0


if __name__ == "__main__":
    sys.exit(main())
