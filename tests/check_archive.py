#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check the ZIP file that GitHub makes of the kit (`git archive` of the committed tree), the file the ChatGPT steps of the README upload.

    python3 tests/check_archive.py

What it holds to:
  - The archive carries no MCP configuration file (`.mcp.json`, `mcp.json`) and no `.app.json`: ChatGPT refuses an uploaded plugin whose
    MCP server it cannot match to a workspace app. The repository keeps `.mcp.json`, which Claude Code reads when it clones the kit, so a
    `.gitattributes` line leaves it out of the archive only.
  - The Codex-style manifest `.codex-plugin/plugin.json` satisfies the checks OpenAI documents for an uploaded plugin
    (developers.openai.com/plugins/deploy/submission-errors): the fields, their lengths, the category, the two icons, the skill and its
    `agents/openai.yaml`.
  - The plugin has one name in every manifest, kebab-case where the formats ask for it, and the title DeepGE wherever a title is free.
Standard library only. A line for each check: PASS or FAIL; the exit code is 1 when a check failed.
"""
import io
import json
import re
import struct
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATEGORIES = {"Productivity", "Creativity", "Developer Tools", "Business & Operations", "Data & Analytics", "Communication",
              "Education & Research", "Security", "Finance", "Healthcare", "Travel", "Entertainment", "Other"}
failed = 0


def check(name: str, ok: bool, detail: str = "") -> None:
    global failed
    failed += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"   {detail}" if detail and not ok else ""))


def one_line(text: str) -> bool:
    return "\n" not in text and "\r" not in text


archive = subprocess.run(["git", "-C", str(ROOT), "archive", "--format=tar", "HEAD"], check=True, capture_output=True).stdout
tar = tarfile.open(fileobj=io.BytesIO(archive))
files = {member.name: tar.extractfile(member).read() for member in tar.getmembers() if member.isfile()}
tracked = set(subprocess.run(["git", "-C", str(ROOT), "ls-tree", "-r", "--name-only", "HEAD"], check=True, capture_output=True, text=True).stdout.split("\n"))

print("== what the archive leaves out ==")
check("the repository keeps .mcp.json, which Claude Code reads", ".mcp.json" in tracked)
check("the archive holds no MCP configuration and no .app.json", not ({".mcp.json", "mcp.json", ".app.json"} & set(files)), str(sorted(set(files) & {".mcp.json", "mcp.json", ".app.json"})))
check("the archive does not carry the .gitattributes that makes it", ".gitattributes" not in files)

print("== the manifests and the skill are there ==")
need = [".claude-plugin/plugin.json", ".claude-plugin/marketplace.json", ".codex-plugin/plugin.json", ".antigravity-plugin/plugin.json",
        "skills/deepge/SKILL.md", "skills/deepge/agents/openai.yaml", "assets/icon.png", "assets/NOTICE.txt", "README.md", "LICENSE"]
check("the archive holds the files the plugin is made of", all(name in files for name in need), str([n for n in need if n not in files]))

print("== the Codex-style manifest, against the checks of an upload ==")
manifest = json.loads(files[".codex-plugin/plugin.json"])
face = manifest.get("interface", {})
check("name: ASCII letters, digits, _ and -, at most 64", re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", manifest.get("name", "")) is not None)
check("version is a semantic version", re.fullmatch(r"\d+\.\d+\.\d+", manifest.get("version", "")) is not None)
check("description: not empty, at most 1,024", 0 < len(manifest.get("description", "").strip()) <= 1024)
check("author.name: not empty, at most 120", 0 < len(manifest.get("author", {}).get("name", "").strip()) <= 120)
check("homepage is an HTTPS address", manifest.get("homepage", "").startswith("https://") and len(manifest["homepage"]) <= 2048)
check("skills points at ./skills/", manifest.get("skills") == "./skills/")
check("displayName: not empty, one line, at most 30", 0 < len(face.get("displayName", "").strip()) <= 30 and one_line(face.get("displayName", "")))
check("shortDescription: not empty, one line, at most 30 (the limit for a public listing, which also fits the 240 of an upload)",
      0 < len(face.get("shortDescription", "").strip()) <= 30 and one_line(face.get("shortDescription", "")))
check("longDescription: not empty, at most 4,000", 0 < len(face.get("longDescription", "").strip()) <= 4000)
check("developerName: not empty, one line, at most 80", 0 < len(face.get("developerName", "").strip()) <= 80 and one_line(face.get("developerName", "")))
check("category is one of the titles that exist", face.get("category", "Other") in CATEGORIES, face.get("category", ""))
check("capabilities is a list of at most 20 texts of at most 120",
      isinstance(face.get("capabilities"), list) and len(face["capabilities"]) <= 20 and all(isinstance(c, str) and 0 < len(c.strip()) <= 120 for c in face["capabilities"]))
check("the listing addresses are HTTPS, at most 1,024",
      all(face[key].startswith("https://") and len(face[key]) <= 1024 for key in ("websiteURL", "supportURL", "privacyPolicyURL", "termsOfServiceURL") if key in face))
for key in ("logo", "composerIcon"):
    path = face.get(key, "")
    data = files.get(path.removeprefix("./"), b"") if path.startswith("./") else b""
    width, height = struct.unpack(">II", data[16:24]) if data[:8] == b"\x89PNG\r\n\x1a\n" else (0, 0)
    check(f"{key} is a ./ path to a square PNG of 48 to 4,096 pixels and at most 5 MiB", bool(data) and width == height and 48 <= width <= 4096 and len(data) <= 5 * 1024 * 1024, f"{path}: {width} x {height}")

print("== the skill ==")
skill = files["skills/deepge/SKILL.md"].decode()
front = re.match(r"---\n(.*?)\n---\n", skill, re.S)
skill_name = re.search(r"^name: (.+)$", front.group(1), re.M).group(1).strip() if front else ""
check("the skill has a name equal to its folder, in lowercase, and a description", skill_name == "deepge" and bool(front) and re.search(r"^description: .+$", front.group(1), re.M) is not None)
check("plugin name and skill name together are at most 64", len(manifest.get("name", "")) + 1 + len(skill_name) <= 64)
openai = files["skills/deepge/agents/openai.yaml"].decode()
check("agents/openai.yaml names the skill's display name and its short description",
      re.search(r'^  display_name: ".+"$', openai, re.M) is not None and re.search(r'^  short_description: ".+"$', openai, re.M) is not None)

print("== one name everywhere ==")
claude = json.loads(files[".claude-plugin/plugin.json"])
market = json.loads(files[".claude-plugin/marketplace.json"])
anti = json.loads(files[".antigravity-plugin/plugin.json"])
check("the name is the same, in lowercase, in the Claude, Codex and Antigravity manifests and the marketplace",
      len({claude["name"], manifest["name"], anti["name"], market["plugins"][0]["name"]}) == 1 and manifest["name"] == manifest["name"].lower())
check("the title is DeepGE wherever a title is free", {claude.get("displayName"), anti.get("displayName"), face.get("displayName"), market["plugins"][0].get("displayName")} == {"DeepGE"})
server = json.loads(subprocess.run(["git", "-C", str(ROOT), "show", "HEAD:.mcp.json"], check=True, capture_output=True, text=True).stdout)["mcpServers"]
check("the server is named DeepGE in .mcp.json", list(server) == ["DeepGE"])

print(f"\n{'FAILED' if failed else 'all checks passed'}")
sys.exit(1 if failed else 0)
