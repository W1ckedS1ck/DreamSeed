"""Unit tests for pure helpers in scripts/telegram_bot.py.

The bot imports the telegram SDK at module load, so the SDK is stubbed here.
Only helpers that do not touch the network are tested.
"""

import asyncio
import importlib
import logging
import sys
import types
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))


def _stub(name: str, **attrs: object) -> None:
    module = types.ModuleType(name)
    module.__dict__.update(attrs)
    sys.modules.setdefault(name, module)


class _Any:
    def __init__(self, *args: object, **kwargs: object) -> None:
        pass


_stub(
    "env_loader", load_env=lambda path: None
)  # bot loads scripts/.env at import; CI has none
_stub("telegram", Update=_Any, Message=_Any)
_stub("telegram.error", NetworkError=Exception)
_stub(
    "telegram.ext",
    ApplicationBuilder=_Any,
    CommandHandler=_Any,
    # Handler annotations are evaluated at import on Python < 3.14, so DEFAULT_TYPE must exist.
    ContextTypes=types.SimpleNamespace(DEFAULT_TYPE=object),
)

bot = importlib.import_module("telegram_bot")


def test_format_backup_name_splits_timestamp() -> None:
    assert (
        bot.format_backup_name("DreamSeed_prod_2026-11-01_12-30.tar.gz")
        == "prod_2026-11-01 12:30"
    )


def test_format_backup_name_without_timestamp_is_returned_stripped() -> None:
    assert bot.format_backup_name("DreamSeed_notes.tar.gz") == "notes"


def test_get_size_formats_megabytes_and_kilobytes() -> None:
    assert bot.get_size(2 * 1048576) == "2MB"
    assert bot.get_size(4096) == "4KB"


def test_get_size_empty_and_missing_file() -> None:
    assert bot.get_size("") == "-"
    assert bot.get_size("/nonexistent/path/backup.tar.gz") == "-"


def test_token_mask_redacts_the_bot_token(monkeypatch) -> None:
    fake_token = "123456:FAKE-token-value"
    monkeypatch.setattr(bot, "TG_TOKEN", fake_token)
    record = logging.LogRecord(
        "httpx",
        logging.INFO,
        __file__,
        1,
        "POST https://api.telegram.org/bot%s/getUpdates",
        (fake_token,),
        None,
    )

    assert bot._TokenMask().filter(record) is True

    message = record.getMessage()
    assert fake_token not in message
    assert "***" in message


def test_token_mask_leaves_other_records_alone(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_TOKEN", "")
    record = logging.LogRecord(
        "httpx", logging.INFO, __file__, 1, "GET /plain", (), None
    )
    assert bot._TokenMask().filter(record) is True
    assert record.getMessage() == "GET /plain"


def _fake_exec(proc):
    async def exec_(*args: object, **kwargs: object):
        return proc

    return exec_


def test_rclone_lsf_parses_and_sorts_lines(monkeypatch) -> None:
    class Proc:
        returncode = 0

        async def communicate(self):
            return b"1700000000.0;old.tar.gz;10\n1800000000.0;new.tar.gz;20\n", b""

    monkeypatch.setattr(bot.asyncio, "create_subprocess_exec", _fake_exec(Proc()))

    assert asyncio.run(bot._rclone_lsf("remote:path")) == [
        ["1800000000.0", "new.tar.gz", "20"],
        ["1700000000.0", "old.tar.gz", "10"],
    ]


def test_rclone_lsf_reports_error_on_nonzero_exit(monkeypatch) -> None:
    class Proc:
        returncode = 1

        async def communicate(self):
            return b"", b""

    monkeypatch.setattr(bot.asyncio, "create_subprocess_exec", _fake_exec(Proc()))

    assert asyncio.run(bot._rclone_lsf("remote:path")) == bot.RCLONE_ERROR


def test_rclone_lsf_kills_child_on_timeout(monkeypatch) -> None:
    killed = []

    class Proc:
        returncode = None

        async def communicate(self):
            await asyncio.sleep(10)

        def kill(self):
            killed.append(True)

        async def wait(self):
            return 0

    monkeypatch.setattr(bot.asyncio, "create_subprocess_exec", _fake_exec(Proc()))
    monkeypatch.setattr(bot, "RCLONE_TIMEOUT", 0.01)

    assert asyncio.run(bot._rclone_lsf("remote:path")) == bot.RCLONE_ERROR
    assert killed == [True]


class _Reply:
    def __init__(self) -> None:
        self.text = ""
        self.parse_mode: str | None = None

    async def reply_text(self, text: str, parse_mode: str | None = None) -> None:
        self.text = text
        self.parse_mode = parse_mode


def _owner_update() -> tuple[types.SimpleNamespace, _Reply]:
    reply = _Reply()
    message = types.SimpleNamespace(reply_to_message=None, reply_text=reply.reply_text)
    update = types.SimpleNamespace(
        effective_chat=types.SimpleNamespace(id=42),
        effective_message=message,
    )
    return update, reply


def test_cmd_backups_escapes_html_in_local_file_names(monkeypatch) -> None:
    update, reply = _owner_update()
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    monkeypatch.setattr(bot, "get_env", lambda: "prod")
    monkeypatch.setattr(
        bot,
        "_local_backups",
        lambda subdir, prefix: [f"{prefix}<b>evil</b>_2026-11-01_12-30.tar.gz"],
    )
    monkeypatch.setattr(bot, "get_size", lambda _: "1MB")

    asyncio.run(bot.cmd_backups(update, None))

    assert reply.parse_mode == "HTML"
    assert "<b>evil</b>" not in reply.text
    assert "&lt;b&gt;evil&lt;/b&gt;" in reply.text


def test_cmd_status_escapes_html_in_gdrive_file_names(monkeypatch) -> None:
    update, reply = _owner_update()
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    monkeypatch.setattr(bot, "get_env", lambda: "prod")
    monkeypatch.setattr(bot, "_local_backups", lambda subdir, prefix: [])

    async def fake_lsf(path: str) -> list[list[str]]:
        if "/project" in path:
            return [
                [
                    "1700000000.0",
                    "DreamSeed_<i>evil</i>_2026-11-01_12-30.tar.gz",
                    "2048",
                ]
            ]
        return []

    monkeypatch.setattr(bot, "_rclone_lsf", fake_lsf)

    asyncio.run(bot.cmd_status(update, None))

    assert reply.parse_mode == "HTML"
    assert "<i>evil</i>" not in reply.text
    assert "&lt;i&gt;evil&lt;/i&gt;" in reply.text


def _update(
    chat_id: int | None,
    *,
    has_message: bool = True,
    reply_from_bot: bool | None = None,
) -> types.SimpleNamespace:
    reply = None
    if reply_from_bot is not None:
        reply = types.SimpleNamespace(
            from_user=types.SimpleNamespace(is_bot=reply_from_bot)
        )
    message = types.SimpleNamespace(reply_to_message=reply) if has_message else None
    chat = types.SimpleNamespace(id=chat_id) if chat_id is not None else None
    return types.SimpleNamespace(effective_chat=chat, effective_message=message)


def test_owner_message_returns_message_for_owner_chat(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    update = _update(42)
    assert bot._owner_message(update) is update.effective_message


def test_owner_message_rejects_update_without_chat(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    assert bot._owner_message(_update(None)) is None


def test_owner_message_rejects_foreign_chat(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    assert bot._owner_message(_update(7)) is None


def test_owner_message_rejects_unset_chat_id(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "")
    assert bot._owner_message(_update(42)) is None


def test_owner_message_rejects_update_without_message(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    assert bot._owner_message(_update(42, has_message=False)) is None


def test_owner_message_rejects_reply_to_bot(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    assert bot._owner_message(_update(42, reply_from_bot=True)) is None


def test_owner_message_allows_reply_to_human(monkeypatch) -> None:
    monkeypatch.setattr(bot, "TG_CHAT_ID", "42")
    update = _update(42, reply_from_bot=False)
    assert bot._owner_message(update) is update.effective_message
