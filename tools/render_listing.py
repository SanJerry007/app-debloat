"""Render the local plugin listing and optionally sync its GitHub About fields."""
import argparse
import json
import re
import subprocess
from pathlib import Path
from urllib.parse import urlsplit


def table(data, language):
    if language == "en":
        headings = ["Tool", "When to Use It", "What It Does"]
        date = f"Sources checked on {data['checked']}."
    else:
        headings = ["工具", "适合什么情况", "具体做法"]
        date = f"资料核对日期：{data['checked']}。"
    rows = [headings, ["---"] * 3]
    for tool in data["tools"]:
        rows.append([f"[{tool['name']}]({tool['source']})", *tool[language]])
    return "\n".join("| " + " | ".join(row) + " |" for row in rows) + "\n\n" + date


def sync_github(owner, repo, lead, topics):
    target = f"repos/{owner}/{repo}"
    current = set(json.loads(subprocess.check_output(["gh", "api", target], encoding="utf-8"))["topics"])
    edit = ["gh", "repo", "edit", f"{owner}/{repo}", "--description", lead]
    for topic in sorted(current - set(topics)):
        edit.extend(["--remove-topic", topic])
    for topic in sorted(set(topics) - current):
        edit.extend(["--add-topic", topic])
    active = subprocess.check_output(["gh", "api", "user", "--jq", ".login"], encoding="utf-8").strip()
    if active != owner:
        raise SystemExit(f"Switch the active GitHub account to {owner} before syncing.")
    subprocess.run(edit, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sync-github", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    manifests = root / ".claude-plugin"
    plugin = json.loads((manifests / "plugin.json").read_text(encoding="utf-8"))
    owner, repo = urlsplit(plugin["homepage"]).path.strip("/").split("/")
    name = plugin["name"]
    skill = root / "skills" / name / "SKILL.md"
    original = skill.read_bytes().decode("utf-8")
    front, body = original.split("\n---", 1)
    description = json.dumps(plugin["description"], ensure_ascii=False)
    front = re.sub(r"(?m)^description:[^\r\n]*", lambda _: f"description: {description}", front)
    updated = front + "\n---" + body
    if updated != original:
        skill.write_bytes(updated.encode("utf-8"))
    marketplace = {
        "name": name,
        "owner": {"name": owner},
        "metadata": {"description": plugin["description"]},
        "plugins": [{"name": name, "source": "./", "description": plugin["description"],
                     "tags": plugin["keywords"]}],
    }
    (manifests / "marketplace.json").write_text(
        json.dumps(marketplace, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    commands = (f"```text\n/plugin install {name} --marketplace {owner}/{repo}\n```\n\n"
                f"```bash\nnpx skills add {owner}/{repo}\n```")
    comparisons = json.loads((root / "alternatives.json").read_text(encoding="utf-8"))
    for filename, language in (("README.md", "en"), ("README_CN.md", "zh")):
        path = root / filename
        text = path.read_bytes().decode("utf-8")
        nl = "\r\n" if "\r\n" in text else "\n"
        updated = text
        for block, contents in (("install", commands), ("comparison", table(comparisons, language))):
            start = f"<!-- generated:{block} -->"
            end = f"<!-- /generated:{block} -->"
            before, rest = updated.split(start, 1)
            _, after = rest.split(end, 1)
            updated = before + start + nl + contents.replace("\n", nl) + nl + end + after
        if updated != text:
            path.write_bytes(updated.encode("utf-8"))
    if args.sync_github:
        english = (root / "README.md").read_text(encoding="utf-8")
        lead = english.split("<!-- /generated:languages -->", 1)[1].strip().split("\n\n", 1)[0]
        sync_github(owner, repo, lead, plugin["keywords"])


if __name__ == "__main__":
    main()
