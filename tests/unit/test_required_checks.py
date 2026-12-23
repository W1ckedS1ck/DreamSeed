"""Mocked tests for the Protect Main ruleset guard.

The live ruleset is a copy of the API shape (conditions/ref_name, bypass_actors,
strict_required_status_checks_policy, target); no test here touches the network.
"""

from __future__ import annotations

import sys
import urllib.error
from email.message import Message
from pathlib import Path
from unittest.mock import call, patch

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))

import check_required_checks as crc

REPO = "acme/demo"
TOKEN = "test-token"
DEFAULT_BRANCH = "main"
EXPECTED = {"ShellCheck", "GitHub Actions Lint"}


def live_ruleset() -> dict:
    """Minimal faithful copy of the live Protect Main API response."""
    return {
        "id": 16500319,
        "name": crc.RULESET_NAME,
        "target": "branch",
        "enforcement": "active",
        "conditions": {
            "ref_name": {"exclude": [], "include": [crc.DEFAULT_BRANCH_REF]}
        },
        "bypass_actors": [],
        "rules": [
            {"type": "deletion"},
            {
                "type": "required_status_checks",
                "parameters": {
                    "strict_required_status_checks_policy": True,
                    "do_not_enforce_on_create": False,
                    "required_status_checks": [
                        {"context": name} for name in sorted(EXPECTED)
                    ],
                },
            },
        ],
    }


def ruleset_summary() -> dict:
    return {
        "id": 16500319,
        "name": crc.RULESET_NAME,
        "target": "branch",
        "enforcement": "active",
    }


def http_error(code: int) -> urllib.error.HTTPError:
    return urllib.error.HTTPError(
        "https://api.github.com/", code, "denied", Message(), None
    )


def status_parameters(ruleset: dict) -> dict:
    return ruleset["rules"][1]["parameters"]


def test_ci_job_names_parses_real_workflow(monkeypatch) -> None:
    root = Path(__file__).resolve().parents[2]
    monkeypatch.setattr(crc, "CI_WORKFLOW", str(root / ".github/workflows/ci.yml"))
    names = crc.ci_job_names()
    assert len(names) >= 10
    assert ".env Parser Contract" in names


def test_ci_job_names_rejects_a_malformed_workflow(tmp_path, monkeypatch) -> None:
    workflow = tmp_path / "ci.yml"
    workflow.write_text("jobs: [not-a-mapping]\n", encoding="utf-8")
    monkeypatch.setattr(crc, "CI_WORKFLOW", str(workflow))
    with pytest.raises(RuntimeError, match="jobs mapping"):
        crc.ci_job_names()


def test_clean_ruleset_has_no_violations() -> None:
    assert crc.find_violations(live_ruleset(), EXPECTED, DEFAULT_BRANCH) == []


def test_find_violations_reports_missing_and_stale_checks() -> None:
    ruleset = live_ruleset()
    status_parameters(ruleset)["required_status_checks"] = [
        {"context": "ShellCheck"},
        {"context": "Gone"},
    ]
    violations = crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    assert "missing required check: GitHub Actions Lint" in violations
    assert "stale required check (no such ci.yml job): Gone" in violations


def test_bypass_actors_must_be_empty() -> None:
    ruleset = live_ruleset()
    ruleset["bypass_actors"] = [{"actor_type": "RepositoryRole", "actor_id": 5}]
    violations = crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    assert any("bypass actor" in v for v in violations)
    assert crc.find_violations(live_ruleset(), EXPECTED, DEFAULT_BRANCH) == []


def test_absent_bypass_actors_field_is_tolerated() -> None:
    """GITHUB_TOKEN without Administration:read cannot see this field."""
    ruleset = live_ruleset()
    del ruleset["bypass_actors"]
    assert crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH) == []


def test_malformed_bypass_actors_is_a_violation() -> None:
    ruleset = live_ruleset()
    ruleset["bypass_actors"] = None
    assert any(
        "bypass_actors" in v
        for v in crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    )


@pytest.mark.parametrize("value", [False, None, "true", 1])
def test_strict_policy_must_be_enabled(value: object) -> None:
    ruleset = live_ruleset()
    status_parameters(ruleset)["strict_required_status_checks_policy"] = value
    violations = crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    assert "strict_required_status_checks_policy is not enabled" in violations


def test_missing_strict_policy_field_is_a_violation() -> None:
    ruleset = live_ruleset()
    del status_parameters(ruleset)["strict_required_status_checks_policy"]
    assert "strict_required_status_checks_policy is not enabled" in crc.find_violations(
        ruleset, EXPECTED, DEFAULT_BRANCH
    )


def test_strict_policy_enabled_passes() -> None:
    assert crc.find_violations(live_ruleset(), EXPECTED, DEFAULT_BRANCH) == []


def test_ruleset_target_must_be_branch() -> None:
    ruleset = live_ruleset()
    ruleset["target"] = "tag"
    violations = crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    assert any("target" in v for v in violations)
    assert crc.find_violations(live_ruleset(), EXPECTED, DEFAULT_BRANCH) == []


@pytest.mark.parametrize(
    ("ref_name", "default_branch", "applies"),
    [
        ({"include": ["~DEFAULT_BRANCH"], "exclude": []}, "main", True),
        ({"include": ["main"], "exclude": []}, "main", True),
        ({"include": ["refs/heads/*"], "exclude": []}, "main", True),
        ({"include": ["~DEFAULT_BRANCH", "main"], "exclude": ["main"]}, "main", False),
        ({"include": ["~DEFAULT_BRANCH"], "exclude": ["refs/heads/*"]}, "main", False),
        ({"include": ["dev"], "exclude": []}, "main", False),
        (
            {"include": ["~DEFAULT_BRANCH"], "exclude": ["~DEFAULT_BRANCH"]},
            "main",
            False,
        ),
        ({"include": ["main"], "exclude": ["main"]}, "main", False),
        ({"include": ["main"]}, "develop", False),
        ({"include": "main", "exclude": []}, "main", False),
        ({"exclude": []}, "main", False),
    ],
)
def test_default_branch_conditions(
    ref_name: dict, default_branch: str, applies: bool
) -> None:
    ruleset = live_ruleset()
    ruleset["conditions"] = {"ref_name": ref_name}
    assert crc.applies_to_default_branch(ruleset, default_branch) is applies
    violations = crc.find_violations(ruleset, EXPECTED, default_branch)
    assert any("does not apply to the default branch" in v for v in violations) is (
        not applies
    )


def test_missing_conditions_do_not_apply_to_default_branch() -> None:
    ruleset = live_ruleset()
    del ruleset["conditions"]
    assert not crc.applies_to_default_branch(ruleset, DEFAULT_BRANCH)
    assert any(
        "does not apply to the default branch" in v
        for v in crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)
    )


def test_fetch_ruleset_returns_detail_payload() -> None:
    detail = live_ruleset()
    with patch.object(crc, "_get", side_effect=[[ruleset_summary()], detail]) as get:
        assert crc.fetch_ruleset(REPO, TOKEN) == detail
    assert get.call_args_list == [
        call(f"/repos/{REPO}/rulesets", TOKEN),
        call(f"/repos/{REPO}/rulesets/16500319", TOKEN),
    ]


@pytest.mark.parametrize("code", [401, 403, 404])
def test_fetch_ruleset_retries_unauthenticated(code: int) -> None:
    detail = live_ruleset()
    with patch.object(
        crc,
        "_get",
        side_effect=[http_error(code), [ruleset_summary()], detail],
    ) as get:
        assert crc.fetch_ruleset(REPO, TOKEN) == detail
    assert get.call_args_list[1] == call(f"/repos/{REPO}/rulesets", None)


def test_fetch_ruleset_does_not_retry_without_token() -> None:
    with (
        patch.object(crc, "_get", side_effect=http_error(403)) as get,
        pytest.raises(urllib.error.HTTPError),
    ):
        crc.fetch_ruleset(REPO, None)
    assert get.call_count == 1


def test_fetch_ruleset_propagates_unexpected_api_error() -> None:
    with (
        patch.object(crc, "_get", side_effect=http_error(500)),
        pytest.raises(urllib.error.HTTPError),
    ):
        crc.fetch_ruleset(REPO, TOKEN)


def test_fetch_ruleset_rejects_malformed_payloads() -> None:
    with (
        patch.object(crc, "_get", return_value={"not": "a list"}),
        pytest.raises(crc.RulesetError, match="did not return a list"),
    ):
        crc.fetch_ruleset(REPO, TOKEN)
    summary = ruleset_summary()
    summary["id"] = "not-an-id"
    with (
        patch.object(crc, "_get", side_effect=[[summary], live_ruleset()]),
        pytest.raises(crc.RulesetError, match="no valid id"),
    ):
        crc.fetch_ruleset(REPO, TOKEN)
    with (
        patch.object(crc, "_get", side_effect=[[ruleset_summary()], ["not", "detail"]]),
        pytest.raises(crc.RulesetError, match="detail is not an object"),
    ):
        crc.fetch_ruleset(REPO, TOKEN)


def test_fetch_ruleset_rejects_missing_or_inactive_ruleset() -> None:
    with (
        patch.object(crc, "_get", return_value=[]),
        pytest.raises(RuntimeError, match="not found"),
    ):
        crc.fetch_ruleset(REPO, TOKEN)
    summary = ruleset_summary()
    summary["enforcement"] = "disabled"
    with (
        patch.object(crc, "_get", return_value=[summary]),
        pytest.raises(RuntimeError, match="not active"),
    ):
        crc.fetch_ruleset(REPO, TOKEN)


def test_fetch_default_branch_uses_repo_metadata() -> None:
    with patch.object(
        crc, "_get", return_value={"default_branch": DEFAULT_BRANCH}
    ) as get:
        assert crc.fetch_default_branch(REPO, TOKEN) == DEFAULT_BRANCH
    get.assert_called_once_with(f"/repos/{REPO}", TOKEN)


def test_fetch_default_branch_rejects_malformed_response() -> None:
    with (
        patch.object(crc, "_get", return_value={}),
        pytest.raises(crc.RulesetError, match="default_branch"),
    ):
        crc.fetch_default_branch(REPO, TOKEN)


def test_fetch_default_branch_propagates_api_error() -> None:
    with (
        patch.object(crc, "_get", side_effect=http_error(403)),
        pytest.raises(urllib.error.HTTPError),
    ):
        crc.fetch_default_branch(REPO, TOKEN)


def test_fetch_required_checks_compatibility_wrapper() -> None:
    with patch.object(crc, "fetch_ruleset", return_value=live_ruleset()) as fetch:
        assert crc.fetch_required_checks(REPO, TOKEN) == EXPECTED
    fetch.assert_called_once_with(REPO, TOKEN)


@pytest.mark.parametrize(
    ("mutate", "message"),
    [
        (lambda r: r.update(rules="oops"), "rules list"),
        (lambda r: r["rules"][1].pop("parameters"), "malformed"),
        (lambda r: status_parameters(r).update(required_status_checks="oops"), "list"),
        (
            lambda r: status_parameters(r).update(
                required_status_checks=[{"context": 7}]
            ),
            "malformed context",
        ),
        (lambda r: r["rules"].pop(), "no required_status_checks rule"),
    ],
)
def test_malformed_ruleset_raises(mutate, message: str) -> None:
    ruleset = live_ruleset()
    mutate(ruleset)
    with pytest.raises(RuntimeError, match=message):
        crc.find_violations(ruleset, EXPECTED, DEFAULT_BRANCH)


def test_main_succeeds_on_healthy_ruleset(monkeypatch, capsys) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    with (
        patch.object(crc, "fetch_ruleset", return_value=live_ruleset()),
        patch.object(crc, "fetch_default_branch", return_value=DEFAULT_BRANCH),
    ):
        assert crc.main() == 0
    assert "OK: 2 PR-facing ci.yml jobs" in capsys.readouterr().out


def test_main_skips_repo_metadata_for_default_branch_sentinel(monkeypatch) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    with (
        patch.object(crc, "fetch_ruleset", return_value=live_ruleset()),
        patch.object(crc, "fetch_default_branch") as fetch,
    ):
        assert crc.main() == 0
    fetch.assert_not_called()


def test_main_resolves_literal_default_branch_condition(monkeypatch) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    ruleset = live_ruleset()
    ruleset["conditions"]["ref_name"]["include"] = [DEFAULT_BRANCH]
    with (
        patch.object(crc, "fetch_ruleset", return_value=ruleset),
        patch.object(crc, "fetch_default_branch", return_value=DEFAULT_BRANCH) as fetch,
    ):
        assert crc.main() == 0
    fetch.assert_called_once()


def test_main_reports_ruleset_drift(monkeypatch, capsys) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    ruleset = live_ruleset()
    ruleset["target"] = "tag"
    with (
        patch.object(crc, "fetch_ruleset", return_value=ruleset),
        patch.object(crc, "fetch_default_branch", return_value=DEFAULT_BRANCH),
    ):
        assert crc.main() == 1
    assert "target" in capsys.readouterr().err


def test_main_reports_api_error(monkeypatch, capsys) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    with patch.object(crc, "fetch_ruleset", side_effect=http_error(403)):
        assert crc.main() == 1
    assert "error:" in capsys.readouterr().err


def test_main_reports_unreadable_ci_workflow(tmp_path, monkeypatch, capsys) -> None:
    monkeypatch.setattr(crc, "CI_WORKFLOW", str(tmp_path / "missing.yml"))
    assert crc.main() == 1
    assert "error:" in capsys.readouterr().err


def test_main_reports_malformed_ruleset(monkeypatch, capsys) -> None:
    monkeypatch.setattr(crc, "ci_job_names", lambda: EXPECTED)
    ruleset = live_ruleset()
    ruleset["rules"][1]["parameters"]["required_status_checks"] = [{"context": 42}]
    with (
        patch.object(crc, "fetch_ruleset", return_value=ruleset),
        patch.object(crc, "fetch_default_branch", return_value=DEFAULT_BRANCH),
    ):
        assert crc.main() == 1
    assert "malformed context" in capsys.readouterr().err
