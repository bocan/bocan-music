#!/usr/bin/env python3
"""Select the SPM package tests needed for a PR's changed paths.

Reads changed repository-relative paths from stdin and prints a JSON array of
{"module": ..., "make": ...} objects for the GitHub Actions test matrix.

A changed module selects itself and every module whose Package.swift depends on
it, transitively. Shared module build inputs outside Modules/ select every
module. App, Xcode test, CI, script and documentation paths do not select a
package module.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

TARGETS = {
    "Observability": "test-observability",
    "Persistence": "test-persistence",
    "Metadata": "test-metadata",
    "Acoustics": "test-acoustics",
    "AudioEngine": "test-audio-engine",
    "Library": "test-library",
    "Subsonic": "test-subsonic",
    "Jellyfin": "test-jellyfin",
    "Podcasts": "test-podcasts",
    "Playback": "test-playback",
    "Scrobble": "test-scrobble",
    "SyncServer": "test-sync-server",
    "UI": "test-ui",
}

DOCS = re.compile(
    r"(^.*\.md$|^docs/|^website/|^CHANGELOG\.md$)"
)

# Inputs that can change what a module package builds or links. Any other
# path outside Modules/ that is not in MODULE_NEUTRAL selects every module.
MODULE_AFFECTING = re.compile(
    r"^(Makefile|Brewfile(\.lock\.json)?|\.ffmpeg-source|\.chromaprint-source|"
    r"Scripts/build-(ffmpeg-lgpl|fpcalc)\.sh|.*Package\.resolved)$"
)

MODULE_NEUTRAL_PREFIXES = (
    ".github/",
    ".claude/",
    ".vscode/",
    "App/",
    "Resources/",
    "Tests/",
    "UITests/",
    "assets/",
    "docs/",
    "website/",
    "Scripts/",
    "Bocan.xcodeproj/",
)

MODULE_NEUTRAL_FILES = {
    ".editorconfig",
    ".gitattributes",
    ".gitignore",
    ".periphery.yml",
    ".swiftformat",
    ".swiftformat-version",
    ".swiftlint-version",
    ".swiftlint.yml",
    ".xcode-version",
    "LICENSE",
    "Secrets.xcconfig.template",
    "project.yml",
    "renovate.json",
    "version.txt",
}


def select_modules(root: Path, changed: list[str]) -> list[dict[str, str]]:
    modules_dir = root / "Modules"
    modules = sorted(
        path.name for path in modules_dir.iterdir() if (path / "Package.swift").is_file()
    )
    deps = {}
    for module in modules:
        text = (modules_dir / module / "Package.swift").read_text(encoding="utf-8")
        deps[module] = set(re.findall(r'\.package\(path:\s*"\.\./([^"]+)"', text))

    dependents = {module: set() for module in modules}
    for module, module_deps in deps.items():
        for dep in module_deps:
            if dep in dependents:
                dependents[dep].add(module)

    affected = set()
    for path in changed:
        if DOCS.match(path):
            continue
        parts = Path(path).parts
        if len(parts) >= 2 and parts[0] == "Modules" and parts[1] in deps:
            affected.add(parts[1])
            stack = [parts[1]]
            while stack:
                current = stack.pop()
                for dependent in dependents[current]:
                    if dependent not in affected:
                        affected.add(dependent)
                        stack.append(dependent)
        elif MODULE_AFFECTING.match(path):
            affected = set(modules)
            break
        elif path in MODULE_NEUTRAL_FILES or path.startswith(MODULE_NEUTRAL_PREFIXES):
            continue
        else:
            affected = set(modules)
            break

    ordered = [module for module in TARGETS if module in affected]
    return [{"module": module, "make": TARGETS[module]} for module in ordered]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="repository root")
    args = parser.parse_args()
    changed = [line.strip() for line in sys.stdin if line.strip()]
    print(json.dumps(select_modules(Path(args.root), changed)))


if __name__ == "__main__":
    main()
