"""Pure finding-processing helpers for scripts/github_posture.py.

These helpers read no network state, perform no I/O beyond reading a JSON
baseline, and never mutate their arguments. They are imported back into
github_posture.py, which re-exports the names for existing callers and tests.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from github_posture import Finding, Report


def _status_for(findings: list[Finding]) -> str:
    if any(f.severity in ("critical", "high") for f in findings):
        return "fail"
    if findings:
        return "warn"
    return "ok"


def _group(items: list[dict], key: str) -> dict[str, list[dict]]:
    grouped: dict[str, list[dict]] = {}
    for item in items:
        grouped.setdefault(str(item.get(key) or "unknown"), []).append(item)
    return grouped


def load_baseline(path: str) -> dict[str, str]:
    """Read a previous JSON report into {fingerprint: title}."""
    try:
        payload = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    baseline: dict[str, str] = {}
    for finding in payload.get("findings") or []:
        fingerprint = finding.get("id")
        if fingerprint:
            baseline[str(fingerprint)] = str(finding.get("title") or "")
    return baseline


def new_and_resolved(
    report: Report, baseline: dict[str, str]
) -> tuple[list[Finding], list[str]]:
    current = {f.fingerprint for f in report.findings}
    new = [f for f in report.sorted_findings() if f.fingerprint not in baseline]
    resolved = [
        title
        for fid, title in baseline.items()
        if fid not in current and fid.split(":", 1)[0] not in report.unavailable
    ]
    return new, resolved
