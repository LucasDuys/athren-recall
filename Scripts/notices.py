#!/usr/bin/env python3
"""Collect upstream notices from the exact Cargo.lock dependency graph."""
import json
from pathlib import Path
import sys

notices = {}
for crate in json.load(sys.stdin)["packages"]:
    if crate["name"] == "recall":
        continue
    root = Path(crate["manifest_path"]).parent
    files = sorted(p for p in root.glob("LICEN*") if p.is_file())
    if not files:
        raise ValueError(f"No license found for {crate['name']}")
    for path in files:
        notices.setdefault(path.read_text().strip(), []).append(
            f"{crate['name']} {crate['version']} ({crate['license']})"
        )
print("Athren Recall · Open source notices\nSee also Fonts/OFL.txt, Rune/LICENSE, Rune/LICENSE-lucide, Sites/SOURCES.md, LICENSE-sqlcipher and LICENSE-reranker.\n")
for license_text, names in notices.items():
    print("\n".join(sorted(names)), "\n\n", license_text, "\n\n", sep="")
