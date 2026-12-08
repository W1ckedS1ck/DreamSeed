"""Render the nginx Jinja2 templates to catch syntax errors and broken includes.

This does not validate nginx semantics; that happens with `nginx -t` on the
server during deploy. Every undeclared variable gets a dummy value, so a
missing default is not reported here.
"""

import json
import re
from pathlib import Path

import jinja2
import pytest
from jinja2 import meta

ROOT = Path(__file__).resolve().parents[2]
TEMPLATE_DIRS = [
    ROOT / "ansible-roles/nginx-ssl/templates",
    ROOT / "ansible-roles/nginx/templates",
]


def _regex_replace(value: str, pattern: str, replacement: str = "") -> str:
    # Ansible filter, same signature for the subset the templates use.
    return re.sub(pattern, replacement, str(value))


ENV = jinja2.Environment(
    loader=jinja2.FileSystemLoader([str(d) for d in TEMPLATE_DIRS]),
    undefined=jinja2.Undefined,
    keep_trailing_newline=True,
)
ENV.filters["regex_replace"] = _regex_replace
ENV.filters["to_json"] = json.dumps
ENV.filters["bool"] = lambda value: str(value).lower() in ("1", "true", "yes", "on")


def _render(name: str, context: dict | None = None) -> str:
    loader = ENV.loader
    assert loader is not None
    source, _, _ = loader.get_source(ENV, name)
    names = meta.find_undeclared_variables(ENV.parse(source))
    values = {n: "x" for n in names}
    values.update(context or {})
    return ENV.from_string(source).render(values)


@pytest.mark.parametrize(
    "name",
    ["vhost-ssl.conf.j2", "nginx.conf.j2", "faro-loader.js.j2"],
)
def test_template_renders(name: str) -> None:
    assert _render(name).strip()


def test_vhost_connectors_keeps_neutral_headers() -> None:
    rendered = _render("vhost-ssl.conf.j2")
    start = rendered.index("location ^~ /connectors")
    end = rendered.index("location ~* adminer", start)
    block = rendered[start:end]
    for header in (
        "Strict-Transport-Security",
        "X-Content-Type-Options",
        "X-Frame-Options",
        "Referrer-Policy",
        "Permissions-Policy",
    ):
        assert header in block, f"{header} dropped on /connectors"
    # A wrong CSP here would break MODX manager AJAX calls; /manager has its
    # own narrow policy, so do not accidentally duplicate one here.
    assert "Content-Security-Policy" not in block


def test_vhost_has_csp_report_collector() -> None:
    # The Report-Only collector is the only source of CSP violation data (see H1).
    rendered = _render("vhost-ssl.conf.j2")
    assert "location = /csp-report" in rendered
    assert "proxy_pass http://127.0.0.1:8099;" in rendered


def test_vhost_uses_sampled_faro_loader() -> None:
    rendered = _render(
        "vhost-ssl.conf.j2",
        {
            "faro_enabled": True,
            "faro_collector_url": "https://collector.example/collect/key",
            "faro_collect_path": "/rum-collect",
            "faro_loader_path": "/theme/js/vendor/faro-loader.js",
            "faro_loader_version": "1",
        },
    )
    assert "location = /rum-collect" in rendered
    assert "faro-loader.js" in rendered
    assert "faro-web-tracing" not in rendered
    assert "return 204;" in rendered
