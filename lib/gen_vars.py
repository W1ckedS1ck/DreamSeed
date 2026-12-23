#!/usr/bin/env python3
"""Generate Ansible extra vars JSON for deploy.sh.

Usage: gen_vars.py TARGET SCRIPT_DIR DST

Reads environment variables and writes a JSON file for --extra-vars.
"""

import json
import os
import re
import sys
from typing import Any

# Any Jinja2 delimiter, including multi-line {% ... %} / {# ... #}: a regex on
# {{.*?}} alone misses those (reproduced).
JINJA_DELIMS = ("{{", "}}", "{%", "%}", "{#", "#}")


def _check_jinja(key, val):
    """Reject extra vars containing Jinja2 delimiters.

    These values are rendered by Ansible in 'content:' / 'template:' blocks,
    so '{{ lookup('pipe', '...') }}' would be remote code execution on the
    server. Every value here comes from trusted local input (target, flags,
    user's own SSH keys), so a Jinja2 delimiter is never legitimate — either
    a bug or an attack. Fail the deploy instead of shipping it.
    """
    if isinstance(val, str) and any(d in val for d in JINJA_DELIMS):
        raise SystemExit(
            f"ERROR: extra var '{key}' contains Jinja2 delimiters ({{{{...}}}}) — "
            "would be evaluated as template code by Ansible. Refusing to deploy."
        )
    if isinstance(val, list):
        for i, item in enumerate(val):
            _check_jinja(f"{key}[{i}]", item)


def main():
    target = sys.argv[1]
    script_dir = sys.argv[2]
    dst = sys.argv[3]

    server_ip = os.environ.get("SERVER_IP", "")
    if server_ip and (
        not re.fullmatch(r"\d{1,3}(?:\.\d{1,3}){3}", server_ip)
        or any(int(octet) > 255 for octet in server_ip.split("."))
    ):
        raise SystemExit(f"ERROR: invalid SERVER_IP {server_ip!r} (expected IPv4)")

    # group_vars/all.yml handles static defaults via lookup('env').
    # Only pass dynamic per-target vars that cannot be expressed in group_vars.
    data: dict[str, Any] = {
        "deploy_env": target,
        "server_ip": server_ip,
        "web_server": os.environ.get("WEB_SERVER", ""),
        "secrets_dir": f"{script_dir}/secrets",
        "scripts_dir": f"{script_dir}/scripts",
    }
    # Ephemeral test servers use a self-signed cert (no certbot DNS-01).
    if target == "test":
        data["ssl_cf_dns_enabled"] = False
    ssh_key = os.environ.get("SSH_PUBLIC_KEY_PATH", "")
    if ssh_key.strip():
        data["ssh_public_key_path"] = ssh_key.strip()
    additional_keys = os.environ.get("ADDITIONAL_SSH_KEYS", "")
    if additional_keys.strip():
        data["additional_ssh_keys"] = [
            k.strip() for k in additional_keys.split("\n") if k.strip()
        ]

    # Fail2ban web-jail whitelist, per target (falls back to generic var).
    # Space-separated IPs/CIDRs; bans at the CF edge would otherwise lock out
    # known developers/AI agents whose dynamic ISP IPs trip the jails.
    env_key = f"FAIL2BAN_IGNOREIP_{target.upper().replace('-', '_')}"
    ignoreip = os.environ.get(env_key, "") or os.environ.get("FAIL2BAN_IGNOREIP", "")
    if ignoreip.strip():
        data["fail2ban_ignoreip"] = " ".join(ignoreip.split())

    for key, val in data.items():
        _check_jinja(key, val)

    fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    # The mode above only applies when the file is created; an existing
    # vars.json (e.g. from an older deploy) keeps its permissions.
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2)


if __name__ == "__main__":
    main()
