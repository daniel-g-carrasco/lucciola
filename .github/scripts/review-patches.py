#!/usr/bin/env python3
"""Compare the RPM patch series with the latest release and main.

Use an isolated Git index. Never check out or execute upstream code.
Conflicts and reverse matches need review, never automatic removal.
"""

import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROJECTS = (
    ("greeter", "noctalia-greeter", "NOCTALIA_GREETER_VERSION"),
    ("umbriel", "umbriel", "UMBRIEL_VERSION"),
)


def git(repo, *args, check=True):
    return subprocess.run(
        ["git", "-C", repo, *args], check=check, capture_output=True, text=True,
        timeout=120,
    )


def series(directory):
    # Both specs use %autosetup, in Patch number order.
    entries = []
    for spec in directory.glob("*.spec"):
        for number, name in re.findall(r"^Patch(\d*):\s+(\S+)", spec.read_text(), re.M):
            entries.append((int(number or 0), directory / name))
    files = [path for _, path in sorted(entries)]
    if not files or set(files) != set(directory.glob("*.patch")):
        raise ValueError(f"{directory.name}: check the RPM patch inventory")
    return files


def inspect(repo, rev, patches):
    git(repo, "read-tree", rev)
    findings = []
    for patch in patches:
        args = ["apply", "--cached"]
        if not git(repo, *args, "--reverse", "--check", patch, check=False).returncode:
            findings.append(f"{patch.name} already present (reverse applies)")
        elif git(repo, *args, patch, check=False).returncode:
            findings.append(f"{patch.name} conflicts or needs a preceding patch")
    return findings


def main():
    report = []
    pins = (ROOT / "Containerfile").read_text()
    for folder, project, arg in PROJECTS:
        patches = series(ROOT / "lucciola" / folder)
        pin = "v" + re.search(rf"^ARG {arg}=([\d.]+)$", pins, re.M)[1]
        slug = f"noctalia-dev/{project}"
        tag = subprocess.check_output(
            ["gh", "api", f"repos/{slug}/releases/latest", "--jq", ".tag_name"],
            text=True, timeout=30,
        ).strip()
        if not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
            raise ValueError(f"Unexpected release tag for {slug}")
        with tempfile.TemporaryDirectory() as repo:
            git(repo, "init", "--bare", "--quiet")
            refs = {"main": "refs/heads/main", tag: f"refs/tags/{tag}", pin: f"refs/tags/{pin}"}
            git(repo, "fetch", "--quiet", "--no-tags", "--depth=1", f"https://github.com/{slug}",
                *(f"{ref}:refs/review/{name}" for name, ref in refs.items()))
            for name in refs:
                ref = f"refs/review/{name}"
                findings = inspect(repo, ref, patches)
                if name == tag and tag != pin:
                    findings.insert(0, f"latest release differs from {pin}")
                if findings:
                    sha = git(repo, "rev-parse", f"{ref}^{{commit}}").stdout.strip()
                    report.append(f"[{project} {name}](https://github.com/{slug}/tree/{sha})")
                    report.extend(f"- {item}" for item in findings)
    if report:
        print("Patch review needed")
        print(*report, sep="\n")


if __name__ == "__main__":
    main()
