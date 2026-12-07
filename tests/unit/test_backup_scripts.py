"""Keep the remote script inventory in sync with what the scripts source."""

from __future__ import annotations

import re
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
BACKUP_TASKS = ROOT / "ansible-roles/backup/tasks/main.yml"
RESTORE_SCRIPT = ROOT / "scripts/RESTORE_ALL.sh"


def uploaded_scripts() -> set[str]:
    tasks = yaml.safe_load(BACKUP_TASKS.read_text())
    for task in tasks:
        if task.get("name") == "Upload backup scripts":
            return set(task["loop"])
    raise AssertionError("Upload backup scripts task not found")


def test_uploaded_scripts_exist() -> None:
    for name in uploaded_scripts():
        assert (ROOT / "scripts" / name).is_file(), f"missing scripts/{name}"


def test_restore_script_sources_are_uploaded() -> None:
    sources = set(
        re.findall(r'^source "\$SCRIPT_DIR/([^"]+)"', RESTORE_SCRIPT.read_text(), re.M)
    )
    assert sources, "no $SCRIPT_DIR sources found in RESTORE_ALL.sh"
    missing = sources - uploaded_scripts()
    assert not missing, f"not shipped to the server: {sorted(missing)}"
