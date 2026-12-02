#!/usr/bin/env python3
# Summarize Dart LCOV coverage without third-party packages.

from __future__ import annotations

import argparse
from pathlib import Path
from typing import Dict, Tuple


def parse_lcov(path: Path) -> Dict[str, Tuple[int, int]]:
    result: Dict[str, Tuple[int, int]] = {}
    current = None
    hit = 0
    found = 0

    def flush() -> None:
        if current is not None:
            result[current] = (hit, found)

    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if raw.startswith("SF:"):
            flush()
            current = raw[3:].strip()
            hit = 0
            found = 0
        elif raw.startswith("LH:"):
            hit += int(raw[3:] or 0)
        elif raw.startswith("LF:"):
            found += int(raw[3:] or 0)
        elif raw == "end_of_record":
            flush()
            current = None
            hit = 0
            found = 0
    flush()
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--lcov", default="coverage/lcov.info")
    parser.add_argument("--out", default="audit_reports/coverage-summary.txt")
    parser.add_argument("--top", type=int, default=20)
    args = parser.parse_args()

    lcov = Path(args.lcov)
    if not lcov.is_file():
        parser.error(f"LCOV file not found: {lcov}")

    entries = parse_lcov(lcov)
    def is_dart_source(path: str) -> bool:
        normalized = path.replace(chr(92), "/")
        normalized = "/" + normalized.lstrip("/")
        return "/lib/" in normalized and normalized.endswith(".dart")

    dart_entries = {
        path: counts for path, counts in entries.items()
        if is_dart_source(path)
    }
    total_hit = sum(hit for hit, _ in dart_entries.values())
    total_found = sum(found for _, found in dart_entries.values())
    percent = 100.0 * total_hit / total_found if total_found else 0.0

    lines = [
        "BLACK HYDRA — DART COVERAGE SUMMARY",
        f"LCOV: {lcov}",
        f"Files with coverage records: {len(dart_entries)}",
        f"Covered lines: {total_hit}/{total_found}",
        f"Line coverage: {percent:.2f}%",
        "",
        "Lowest coverage (files with executable lines):",
    ]

    rows = []
    for path, (hit, found) in dart_entries.items():
        if found:
            rows.append((100.0 * hit / found, path, hit, found))
    for pct, path, hit, found in sorted(rows)[:max(1, args.top)]:
        lines.append(f"{pct:6.2f}%  {hit:5d}/{found:5d}  {path}")

    output = Path(args.out)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines))
    print(f"\nSaved: {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
