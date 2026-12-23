"""Guard rails for the uv-based Python install path.

pip is ~10x slower than uv on hash-pinned installs, and every workflow that
installs Python deps runs on the CI critical path. This test fails if a `pip
install` slips back into a workflow or composite action.
"""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

WORKFLOWS = ROOT / ".github/workflows"
ACTIONS = ROOT / ".github/actions"

# pip, pip3 and pip3.12 are all pip; `uv pip install` is the approved path.
PIP_INSTALL = re.compile(r"(?<!uv )(?<![\w.-])pip(?:\d+(?:\.\d+)*)?\s+install\b")
# A comment mentioning pip is not a command.
YAML_COMMENT = re.compile(r"(?:^|\s)#.*$", re.MULTILINE)


def _ci_code(path: Path) -> str:
    return YAML_COMMENT.sub("", path.read_text(encoding="utf-8"))


def _ci_files() -> list[Path]:
    files = sorted(WORKFLOWS.glob("*.yml"))
    files.extend(sorted(ACTIONS.glob("*/action.yml")))
    return files


def test_pip_install_pattern_catches_variants_but_not_uv_or_comments() -> None:
    for command in ("pip install x", "pip3 install x", "pip3.12 install x"):
        assert PIP_INSTALL.search(command), command
    assert not PIP_INSTALL.search("uv pip install x")
    assert not PIP_INSTALL.search(YAML_COMMENT.sub("", "# pip install is slow\n"))


def test_no_pip_install_in_ci() -> None:
    offenders = [
        str(path.relative_to(ROOT))
        for path in _ci_files()
        if PIP_INSTALL.search(_ci_code(path))
    ]
    assert not offenders, (
        "Use `uv pip install` instead of `pip install` in CI "
        f"(offenders: {', '.join(offenders)})"
    )


def test_requirements_installs_use_uv() -> None:
    for path in _ci_files():
        text = path.read_text(encoding="utf-8")
        if "-r ci/requirements.txt" not in text:
            continue
        assert (
            "uv pip install --system --require-hashes -r ci/requirements.txt" in text
        ), f"{path.relative_to(ROOT)} must install ci/requirements.txt with uv"
