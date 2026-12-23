"""Assert that the live Protect Main ruleset mirrors PR-facing ci.yml jobs.

Root cause of the 2026-10-18 incident: the Protect Main ruleset required only 8
of the 12 ci.yml jobs, so Renovate's platformAutomerge merged a PR whose
"GitHub Actions Security" check was red. Required checks live in GitHub, not in
the repo, so this drift is otherwise invisible until a red check slips through.

A matching name list alone is not enough: bypass actors, a lax status-check
policy, or a ruleset aimed at another branch all let a red check through. This
guard therefore validates the whole ruleset shape returned by the API.
"""

from __future__ import annotations

import fnmatch
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any

import yaml

RULESET_NAME = "Protect Main"
CI_WORKFLOW = ".github/workflows/ci.yml"
# Push-only jobs cannot be required status checks on pull requests.
PUSH_ONLY = {"Deploy Check", "CI Summary"}
# GitHub's sentinel for "the repository's default branch" in ruleset conditions.
DEFAULT_BRANCH_REF = "~DEFAULT_BRANCH"
API = "https://api.github.com"


class RulesetError(RuntimeError):
    """The ruleset API returned a payload this guard cannot trust."""


def _get(path: str, token: str | None) -> Any:
    req = urllib.request.Request(
        f"{API}{path}",
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "required-checks-drift",
        },
    )
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)


def _get_with_fallback(path: str, token: str | None) -> Any:
    """Retry read-only calls unauthenticated when the token lacks access.

    GITHUB_TOKEN may lack the Administration:read scope; the repo is public, so
    the anonymous endpoint is a valid fallback. 403 also covers rate limiting,
    where retrying anonymously is harmless (and fails closed if it still 403s).
    """
    try:
        return _get(path, token)
    except urllib.error.HTTPError as exc:
        if token and exc.code in (401, 403, 404):
            return _get(path, None)
        raise


def fetch_ruleset(repo: str, token: str | None) -> dict[str, Any]:
    """Return the full Protect Main ruleset from the API."""
    rulesets = _get_with_fallback(f"/repos/{repo}/rulesets", token)
    if not isinstance(rulesets, list):
        raise RulesetError("rulesets API did not return a list")
    ruleset = next(
        (r for r in rulesets if isinstance(r, dict) and r.get("name") == RULESET_NAME),
        None,
    )
    if ruleset is None:
        raise RuntimeError(f"ruleset {RULESET_NAME!r} not found")
    if ruleset.get("enforcement") != "active":
        raise RuntimeError(f"ruleset {RULESET_NAME!r} is not active")
    ruleset_id = ruleset.get("id")
    if not isinstance(ruleset_id, int):
        raise RulesetError(f"ruleset {RULESET_NAME!r} has no valid id")
    detail = _get_with_fallback(f"/repos/{repo}/rulesets/{ruleset_id}", token)
    if not isinstance(detail, dict):
        raise RulesetError(f"ruleset {RULESET_NAME!r} detail is not an object")
    return detail


def fetch_default_branch(repo: str, token: str | None) -> str:
    """Resolve the literal default branch name used by ref_name conditions."""
    info = _get_with_fallback(f"/repos/{repo}", token)
    if not isinstance(info, dict) or not isinstance(info.get("default_branch"), str):
        raise RulesetError("repository API did not return a default_branch")
    return info["default_branch"]


def fetch_required_checks(repo: str, token: str | None) -> set[str]:
    """Compatibility wrapper: just the required context names."""
    return required_checks(fetch_ruleset(repo, token))


def _status_checks_parameters(ruleset: dict[str, Any]) -> dict[str, Any]:
    rules = ruleset.get("rules")
    if not isinstance(rules, list):
        raise RulesetError(f"ruleset {RULESET_NAME!r} has no valid rules list")
    for rule in rules:
        if isinstance(rule, dict) and rule.get("type") == "required_status_checks":
            parameters = rule.get("parameters")
            if not isinstance(parameters, dict):
                raise RulesetError(
                    f"ruleset {RULESET_NAME!r} has malformed required_status_checks"
                )
            return parameters
    raise RuntimeError(f"ruleset {RULESET_NAME!r} has no required_status_checks rule")


def required_checks(ruleset: dict[str, Any]) -> set[str]:
    """Extract context names, rejecting malformed entries rather than skipping them."""
    checks = _status_checks_parameters(ruleset).get("required_status_checks")
    if not isinstance(checks, list):
        raise RulesetError("required_status_checks is not a list")
    contexts = set()
    for check in checks:
        if not isinstance(check, dict) or not isinstance(check.get("context"), str):
            raise RulesetError("required_status_checks has a malformed context")
        contexts.add(check["context"])
    return contexts


def _matches_any(patterns: list[str], targets: set[str]) -> bool:
    return any(
        fnmatch.fnmatchcase(target, pattern)
        for pattern in patterns
        for target in targets
    )


def applies_to_default_branch(
    ruleset: dict[str, Any], default_branch: str | None
) -> bool:
    """Check target/conditions, including GitHub's ~DEFAULT_BRANCH sentinel.

    GitHub matches a ref when it matches at least one include pattern and no
    exclude pattern, so an exclude always wins. Patterns are fnmatch globs
    (e.g. refs/heads/*), not literal names.
    """
    conditions = ruleset.get("conditions")
    if not isinstance(conditions, dict):
        return False
    ref_name = conditions.get("ref_name")
    if not isinstance(ref_name, dict):
        return False
    include, exclude = ref_name.get("include"), ref_name.get("exclude")
    if not isinstance(include, list) or not isinstance(exclude, list):
        return False
    included = [item for item in include if isinstance(item, str)]
    excluded = [item for item in exclude if isinstance(item, str)]
    targets = {DEFAULT_BRANCH_REF}
    if default_branch:
        targets |= {default_branch, f"refs/heads/{default_branch}"}
    return _matches_any(included, targets) and not _matches_any(excluded, targets)


def find_violations(
    ruleset: dict[str, Any], expected: set[str], default_branch: str | None
) -> list[str]:
    """Return every drift finding; an empty list means the ruleset is safe."""
    violations = []
    if ruleset.get("target") != "branch":
        violations.append(
            f"ruleset target is {ruleset.get('target')!r}, expected 'branch'"
        )
    if not applies_to_default_branch(ruleset, default_branch):
        violations.append(
            "ruleset does not apply to the default branch "
            f"(ref_name.include must contain {DEFAULT_BRANCH_REF} or "
            "the default branch, and not exclude it)"
        )
    # GitHub hides bypass_actors from tokens without Administration:read. The
    # default GITHUB_TOKEN in ci.yml is contents:read, so the field may be
    # absent from an otherwise valid detail response — do not fail on that.
    # A visible-but-wrong value still fails, and the daily GitHub Posture job
    # (which has a read-only fine-grained token) checks bypass actors too.
    if "bypass_actors" in ruleset:
        actors = ruleset["bypass_actors"]
        if not isinstance(actors, list):
            violations.append("ruleset has no valid bypass_actors list")
        elif actors:
            violations.append(
                f"ruleset has {len(actors)} bypass actor(s); bypass_actors must be empty"
            )
    parameters = _status_checks_parameters(ruleset)
    if parameters.get("strict_required_status_checks_policy") is not True:
        violations.append("strict_required_status_checks_policy is not enabled")
    required = required_checks(ruleset)
    for name in sorted(expected - required):
        violations.append(f"missing required check: {name}")
    for name in sorted(required - expected):
        violations.append(f"stale required check (no such ci.yml job): {name}")
    return violations


def ci_job_names() -> set[str]:
    with open(CI_WORKFLOW, encoding="utf-8") as fh:
        try:
            workflow = yaml.safe_load(fh)
        except yaml.YAMLError as exc:
            raise RuntimeError(f"invalid YAML in {CI_WORKFLOW}: {exc}") from exc
    jobs = workflow.get("jobs") if isinstance(workflow, dict) else None
    if not isinstance(jobs, dict):
        raise RuntimeError(f"{CI_WORKFLOW} has no jobs mapping")
    names = set()
    for job_id, job in jobs.items():
        if not isinstance(job, dict):
            raise RuntimeError(f"{CI_WORKFLOW}: job {job_id!r} is not a mapping")
        # GitHub falls back to the job id when a job has no explicit name.
        names.add(str(job.get("name", job_id)))
    return names


def main() -> int:
    repo = os.environ.get("GITHUB_REPOSITORY", "W1ckedS1ck/DreamSeed")
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")

    try:
        expected = ci_job_names() - PUSH_ONLY
        ruleset = fetch_ruleset(repo, token)
        # The live ruleset uses GitHub's ~DEFAULT_BRANCH sentinel. Only query
        # repo metadata when conditions name the branch literally.
        default_branch = (
            None
            if applies_to_default_branch(ruleset, None)
            else fetch_default_branch(repo, token)
        )
        violations = find_violations(ruleset, expected, default_branch)
        if "bypass_actors" not in ruleset:
            print(
                "note: bypass_actors is not exposed to this token; "
                "the daily GitHub Posture job checks it instead"
            )
    except (OSError, RuntimeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if violations:
        print(f"Protect Main is out of sync with {CI_WORKFLOW}:", file=sys.stderr)
        for violation in violations:
            print(f"  {violation}", file=sys.stderr)
        print("Update Settings -> Rules -> Protect Main to match.", file=sys.stderr)
        return 1

    print(
        f"OK: {len(expected)} PR-facing ci.yml jobs are all required on {RULESET_NAME}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
