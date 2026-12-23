"""Focused tests for the pure helpers in scripts/github_posture_lib.py.

The helpers are re-exported by github_posture, so both import paths must
resolve to the same functions and keep the same behaviour.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))

import github_posture as gp
import github_posture_lib as lib

EXTRACTED = ("_group", "_status_for", "load_baseline", "new_and_resolved")


def test_helpers_are_reexported_without_wrappers() -> None:
    for name in EXTRACTED:
        assert getattr(gp, name) is getattr(lib, name)


def test_status_for_severity_ordering() -> None:
    def finding(severity: str) -> gp.Finding:
        return gp.Finding(check="check", severity=severity, title="title")

    assert lib._status_for([]) == "ok"
    assert lib._status_for([finding("medium")]) == "warn"
    assert lib._status_for([finding("high")]) == "fail"
    assert lib._status_for([finding("critical")]) == "fail"


def test_group_uses_the_key_and_falls_back_to_unknown() -> None:
    items: list[dict] = [
        {"kind": "a", "n": 1},
        {"kind": "a", "n": 2},
        {"kind": "", "n": 3},
        {"n": 4},
    ]

    grouped = lib._group(items, "kind")

    assert list(grouped) == ["a", "unknown"]
    assert grouped["a"] == items[:2]
    assert grouped["unknown"] == items[2:]


def test_load_baseline_reads_fingerprints_and_ignores_bad_input(
    tmp_path: Path,
) -> None:
    baseline_file = tmp_path / "baseline.json"
    baseline_file.write_text(
        json.dumps(
            {
                "findings": [
                    {"id": "check:key:high", "title": "old title"},
                    {"id": "", "title": "ignored"},
                ]
            }
        ),
        encoding="utf-8",
    )

    assert lib.load_baseline(str(baseline_file)) == {"check:key:high": "old title"}
    assert lib.load_baseline(str(tmp_path / "missing.json")) == {}

    broken = tmp_path / "broken.json"
    broken.write_text("not json", encoding="utf-8")
    assert lib.load_baseline(str(broken)) == {}


@pytest.mark.parametrize(
    "payload",
    ["[]", '{"findings": [null]}', '{"findings": "oops"}'],
)
def test_load_baseline_rejects_valid_json_with_the_wrong_shape(
    tmp_path: Path, payload: str
) -> None:
    baseline_file = tmp_path / "baseline.json"
    baseline_file.write_text(payload, encoding="utf-8")

    with pytest.raises(ValueError, match=r"baseline|findings"):
        lib.load_baseline(str(baseline_file))


def test_new_and_resolved_respects_unavailable_checks() -> None:
    report = gp.Report(repo="acme/demo", generated_at="2023-11-14T22:13:20+00:00")
    report.findings = [
        gp.Finding(
            check="secret_scanning",
            severity="high",
            title="still open",
            key="token",
        ),
        gp.Finding(check="actions", severity="medium", title="fixed", key="x"),
    ]
    report.unavailable = {"dependabot"}
    baseline = {
        "dependabot:alerts:medium": "resolved but check was unreadable",
        "actions:x:medium": "fixed",
        "ruleset:drift:high": "old drift title",
    }

    new, resolved = lib.new_and_resolved(report, baseline)

    assert [f.title for f in new] == ["still open"]
    assert resolved == ["old drift title"]
