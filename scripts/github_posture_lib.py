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
    """Read a previous JSON report into {fingerprint: title}.

    Unreadable/malformed JSON is ignored (a missing baseline only means every
    finding is new), but a file that parses yet is not a posture report raises
    ValueError: silently treating it as empty would re-alert everything.
    """
    try:
        payload = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    if not isinstance(payload, dict):
        raise ValueError(f"{path}: baseline must be a JSON object")
    findings = payload.get("findings") or []
    if not isinstance(findings, list):
        raise ValueError(f"{path}: 'findings' must be a list")
    baseline: dict[str, str] = {}
    for finding in findings:
        if not isinstance(finding, dict):
            raise ValueError(f"{path}: every entry in 'findings' must be an object")
        fingerprint = finding.get("id")
        if fingerprint:
            baseline[str(fingerprint)] = str(finding.get("title") or "")
    return baseline


def new_and_resolved(
    report: Report, baseline: dict[str, str]
) -> tuple[list[Finding], list[str]]:
    current = {f.fingerprint for f in report.findings}
    new = [f for f in report.sorted_findings() if f.fingerprint not in baseline]
    if report.checks.get("api") == "fail":
        # Nothing was audited this run (no repository metadata), so every
        # baseline finding would look resolved. Report none as resolved.
        return new, []
    resolved = [
        title
        for fid, title in baseline.items()
        if fid not in current and fid.split(":", 1)[0] not in report.unavailable
    ]
    return new, resolved
