#!/usr/bin/env python3

import asyncio
import html
import logging
import os
import socket
import sys
import threading
from datetime import UTC, datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

from env_loader import load_env
from telegram import Message, Update
from telegram.error import NetworkError
from telegram.ext import ApplicationBuilder, CommandHandler, ContextTypes

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
    stream=sys.stdout,
)
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)

log = logging.getLogger("dreamseed-bot")

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
load_env(os.path.join(SCRIPT_DIR, ".env"))

TG_TOKEN = os.environ.get("TG_TOKEN", "")
TG_CHAT_ID = os.environ.get("TG_CHAT_ID", "")
TG_THREAD_STR = os.environ.get("TG_THREAD_ID", "").strip()
TG_THREAD_ID = int(TG_THREAD_STR) if TG_THREAD_STR.isdigit() else None


class _TokenMask(logging.Filter):
    """Redact the bot token from every log record (httpx/PTB may log full URLs)."""

    def filter(self, record: logging.LogRecord) -> bool:
        if TG_TOKEN and TG_TOKEN in record.getMessage():
            record.msg = record.getMessage().replace(TG_TOKEN, "***")
            record.args = ()
        return True


def _install_token_mask() -> None:
    # Attach the redaction filter to every root HANDLER, not to the root
    # logger. Logger-level filters only see records logged through that exact
    # logger; records from child loggers (httpx, httpcore, PTB) bypass them
    # and reach the root handlers directly — where a handler-level filter
    # still applies.
    mask = _TokenMask()
    for handler in logging.getLogger().handlers:
        handler.addFilter(mask)


_install_token_mask()

BACKUP_DIR = os.environ.get("BACKUP_DIR", "/home/ubuntu/backups")
RCLONE_REMOTE = os.environ.get("RCLONE_REMOTE", "gdrive-crypt")
RCLONE_TIMEOUT = 30
# Shown in /status when rclone fails: an empty list would read as "no cloud
# backups" and hide the failure.
RCLONE_ERROR = [["", "⚠️ rclone error", "-"]]
REMOTE_BASE = os.environ.get("REMOTE_BASE", "DreamSeed/backups")
BOT_USERNAME = os.environ.get("BOT_USERNAME", "DreamSeedOnline_bot")
DB_PREFIX = os.environ.get("DB_PREFIX", "db_")


def _owner_message(update: Update) -> Message | None:
    """The message a command should answer, or None when the update is not for us.

    Explicit ``is None`` guards, not asserts: ``python -O`` strips asserts, and a
    missing chat/message is a normal condition here (channel posts, edited
    messages) — not an invariant violation. ``effective_message`` is PTB's
    canonical accessor; ``update.message`` is None for anything that is not a
    plain message.
    """
    chat = update.effective_chat
    if chat is None:
        log.warning("Update without effective_chat — ignored")
        return None
    if not TG_CHAT_ID:
        log.error("TG_CHAT_ID not set — all messages rejected")
        return None
    chat_id = str(chat.id)
    if chat_id != TG_CHAT_ID:
        log.warning("Ignored message from unauthorized chat: %s", chat_id)
        return None
    message = update.effective_message
    if message is None:
        log.warning("Update without a message — ignored")
        return None
    reply = message.reply_to_message
    if reply is not None and reply.from_user is not None and reply.from_user.is_bot:
        return None
    return message


def get_env() -> str:
    env = os.environ.get("ENV", "")
    if env:
        return "prod" if env.startswith("prod") else "dev"
    return "prod" if "prod" in socket.gethostname() else "dev"


def format_backup_name(filename: str, prefix: str = "DreamSeed_") -> str:
    name = filename.replace(prefix, "").replace(".tar.gz", "").replace(".sql.gz", "")
    parts = name.rsplit("_", 1)
    if len(parts) == 2:
        return f"{parts[0]} {parts[1].replace('-', ':')}"
    return name


def get_size(filepath_or_bytes):
    if not filepath_or_bytes:
        return "-"
    try:
        if isinstance(filepath_or_bytes, str) and not filepath_or_bytes.isdigit():
            size = os.path.getsize(filepath_or_bytes)
        else:
            size = int(filepath_or_bytes)
        return f"{size // 1048576}MB" if size > 1048576 else f"{size // 1024}KB"
    except (OSError, ValueError):
        return "-"


def _esc(value: object) -> str:
    """Escape text interpolated into a parse_mode="HTML" message."""
    return html.escape(str(value), quote=False)


def _local_backups(subdir: str, prefix: str) -> list:
    path = os.path.join(BACKUP_DIR, subdir)
    try:
        files = [f for f in os.listdir(path) if f.startswith(prefix)]
        return sorted(
            files, key=lambda x: os.path.getmtime(os.path.join(path, x)), reverse=True
        )
    except OSError:
        return []


async def _rclone_lsf(path: str) -> list:
    try:
        proc = await asyncio.create_subprocess_exec(
            "rclone",
            "lsf",
            path,
            "--files-only",
            "--format",
            "tps",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
    except OSError:
        return list(RCLONE_ERROR)
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), timeout=RCLONE_TIMEOUT)
    except TimeoutError:
        # wait_for cancels communicate() but leaves the child running.
        proc.kill()
        await proc.wait()
        return list(RCLONE_ERROR)
    if proc.returncode != 0:
        return list(RCLONE_ERROR)
    try:
        lines = [
            line.split(";", 2) for line in out.decode().strip().split("\n") if line
        ]
    except UnicodeDecodeError:
        return list(RCLONE_ERROR)
    return sorted(lines, key=lambda x: x[0], reverse=True) if lines else []


async def cmd_status(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    reply_to = _owner_message(update)
    if reply_to is None:
        return

    env = get_env()
    proj_files = _local_backups("project", "DreamSeed_")
    db_files = _local_backups("db", "db_")
    tiles_files = _local_backups("tiles", "DreamSeed_tiles_")

    env_suffix = "" if env == "prod" else f"-{env}"
    cloud_proj, cloud_db, cloud_tiles = await asyncio.gather(
        _rclone_lsf(f"{RCLONE_REMOTE}:{REMOTE_BASE}/project{env_suffix}/"),
        _rclone_lsf(f"{RCLONE_REMOTE}:{REMOTE_BASE}/db{env_suffix}/"),
        _rclone_lsf(f"{RCLONE_REMOTE}:{REMOTE_BASE}/tiles{env_suffix}/"),
    )

    msg = f"📊 <b>Backup Status</b> — {env}\n\n📁 Local:\n"
    for f in proj_files[:2]:
        size = get_size(os.path.join(BACKUP_DIR, "project", f))
        msg += f"  🖥 {_esc(format_backup_name(f))} ({size})\n"
    for f in db_files[:2]:
        size = get_size(os.path.join(BACKUP_DIR, "db", f))
        msg += f"  🗄 {_esc(format_backup_name(f, DB_PREFIX))} ({size})\n"
    for f in tiles_files[:1]:
        size = get_size(os.path.join(BACKUP_DIR, "tiles", f))
        msg += f"  🗺 {_esc(f)} ({size})\n"
    msg += "\n☁️ GDrive:\n"
    for line in cloud_proj[:2]:
        msg += f"  🖥 {_esc(format_backup_name(line[1]))} ({get_size(line[2])})\n"
    for line in cloud_db[:2]:
        msg += (
            f"  🗄 {_esc(format_backup_name(line[1], DB_PREFIX))} "
            f"({get_size(line[2])})\n"
        )
    for line in cloud_tiles[:1]:
        msg += f"  🗺 {_esc(line[1])} ({get_size(line[2])})\n"
    msg += f"\n⏰ Last check: {datetime.now(UTC).strftime('%d.%m %H:%M')}"

    await reply_to.reply_text(msg, parse_mode="HTML")


async def cmd_backups(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    reply_to = _owner_message(update)
    if reply_to is None:
        return

    env = get_env()
    proj_files = _local_backups("project", "DreamSeed_")[:5]
    db_files = _local_backups("db", "db_")[:5]

    msg = f"🖥 <b>Last 5 Projects</b> — {env}\n\n"
    msg += "\n".join(
        f"{_esc(format_backup_name(f))} "
        f"({get_size(os.path.join(BACKUP_DIR, 'project', f))})"
        for f in proj_files
    )
    msg += f"\n\n🗄 <b>Last 5 DB</b> — {env}\n\n"
    msg += "\n".join(
        f"{_esc(format_backup_name(f, DB_PREFIX))} "
        f"({get_size(os.path.join(BACKUP_DIR, 'db', f))})"
        for f in db_files
    )

    await reply_to.reply_text(msg, parse_mode="HTML")


async def cmd_start(update: Update, context: ContextTypes.DEFAULT_TYPE) -> None:
    reply_to = _owner_message(update)
    if reply_to is None:
        return
    await reply_to.reply_text("Use /status or /backups")


# --- Health endpoint (Better Stack "Telegram Bot" monitor probes /bot-health,
#     nginx proxies it here). Must stay up for the whole bot lifetime. ---
HEALTH_PORT = 8553


class HealthHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"OK")
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, format, *args):
        log.debug("health: %s", format % args)


def start_health_server():
    try:
        server = HTTPServer(("127.0.0.1", HEALTH_PORT), HealthHandler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        log.info("Health endpoint listening on http://127.0.0.1:%d/health", HEALTH_PORT)
    except OSError as e:
        log.warning("Health endpoint not started: %s", e)


async def on_error(update: object, context: ContextTypes.DEFAULT_TYPE) -> None:
    err = context.error
    # Transient upstream hiccups (e.g. Telegram 502 Bad Gateway on getUpdates)
    # are auto-retried by the library; log one line instead of a full traceback.
    if isinstance(err, NetworkError):
        log.warning("Transient Telegram network error (auto-retried): %s", err)
    else:
        log.error("Unhandled exception in handler", exc_info=err)


def main() -> None:
    if not TG_TOKEN:
        log.error("TG_TOKEN not set")
        sys.exit(1)
    if not TG_CHAT_ID:
        log.error("TG_CHAT_ID not set")
        sys.exit(1)

    start_health_server()

    app = (
        ApplicationBuilder()
        .token(TG_TOKEN)
        .read_timeout(30)
        .write_timeout(10)
        .connect_timeout(10)
        .build()
    )

    app.add_handler(CommandHandler("start", cmd_start))
    app.add_handler(CommandHandler("status", cmd_status))
    app.add_handler(CommandHandler("backups", cmd_backups))
    app.add_handler(CommandHandler("backup", cmd_backups))
    app.add_error_handler(on_error)

    log.info("Bot started (asyncio + python-telegram-bot)")
    app.run_polling(allowed_updates=["message"])


if __name__ == "__main__":
    main()
