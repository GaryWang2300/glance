"""Talks to the Claude Code program on this computer, so it uses the person's own Claude plan. No API key is involved.

Claude gets no tools: it can't open files, run anything or use other connections. Chats aren't saved.
"""
import base64
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

WINDOWS = sys.platform == "win32"
# Only the basics are passed on, so a stray API key can never cause a bill.
PASSED_ON = {"HOME", "USER", "LOGNAME", "LANG", "PATH", "TMPDIR", "XDG_CONFIG_HOME", "XDG_RUNTIME_DIR", "CLAUDE_CONFIG_DIR",
             "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY",
             "USERPROFILE", "USERNAME", "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA", "PROGRAMFILES", "SYSTEMROOT",
             "SYSTEMDRIVE", "COMSPEC", "PATHEXT", "TEMP", "TMP", "CLAUDE_CODE_GIT_BASH_PATH"}


def environment() -> dict[str, str]:
    return {k: v for k, v in os.environ.items() if k.upper() in PASSED_ON}


def program() -> list[str] | None:
    if stand_in := os.environ.get("GLANCE_TEST_CLAUDE"):  # the automated tests have no Claude account
        return json.loads(stand_in)
    usual = Path.home() / ".local/bin" / ("claude.exe" if WINDOWS else "claude")
    if usual.exists():
        return [str(usual)]
    # The npm version on Windows is a .cmd file, which can't be given long instructions safely.
    found = shutil.which("claude.exe" if WINDOWS else "claude")
    return [found] if found else None


NOT_INSTALLED = "Claude Code isn't installed on this computer, and Glance needs it to use your Claude plan. The setup steps are in the README."


def _open(arguments: list[str], **options) -> subprocess.Popen:
    command = program()
    if command is None:
        raise FileNotFoundError(NOT_INSTALLED)
    empty = Path(tempfile.gettempdir()) / f"Glance-empty-{os.getpid()}"
    empty.mkdir(exist_ok=True, mode=0o700)
    return subprocess.Popen(command + arguments, env=environment(), cwd=empty, creationflags=subprocess.CREATE_NO_WINDOW if WINDOWS else 0, **options)


class ClaudeSession:
    """Events, given to on_event from other threads: ("text", words), ("done", None) or ("failed", why)."""

    def __init__(self, model: str, system: str, on_event):
        self.on_event, self.complaint = on_event, b""
        pipe = subprocess.PIPE
        self.process = _open(["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                              "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--model", model,
                              "--system-prompt", system], stdin=pipe, stdout=pipe, stderr=pipe)
        self.lines: queue.SimpleQueue = queue.SimpleQueue()
        self.errors = threading.Thread(target=self._read_errors, daemon=True)
        self.errors.start()
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=self._write, daemon=True).start()

    def send(self, text: str, picture: tuple[bytes, str] | None) -> None:
        self.lines.put(message(text, picture))

    def stop(self) -> None:
        self.lines.put(None)
        if self.process.poll() is None:
            self.process.terminate()

    def _write(self):
        # On its own thread, because a big picture fills the pipe until Claude reads it.
        while (line := self.lines.get()) is not None:
            try:
                self.process.stdin.write(line)
                self.process.stdin.flush()
            except (OSError, ValueError):
                return

    def _read(self):
        for line in self.process.stdout:
            if event := parse(line):
                self.on_event(event)
        self.errors.join(2)
        self.on_event(("failed", explain(self.complaint.decode("utf-8", "replace").strip())))
        self.lines.put(None)

    def _read_errors(self):
        for line in self.process.stderr:
            self.complaint = (self.complaint + line)[-400:]


def message(text: str, picture: tuple[bytes, str] | None) -> bytes:
    content = []
    if picture:
        data, kind = picture
        content.append({"type": "image", "source": {"type": "base64", "media_type": kind, "data": base64.b64encode(data).decode()}})
    content.append({"type": "text", "text": text})
    return json.dumps({"type": "user", "message": {"role": "user", "content": content}}).encode() + b"\n"


def parse(line: bytes) -> tuple | None:
    try:
        d = json.loads(line)
    except ValueError:
        return None
    if not isinstance(d, dict):
        return None
    if d.get("type") == "stream_event":
        event = d.get("event") or {}
        delta = event.get("delta") or {}
        if event.get("type") == "content_block_delta" and delta.get("type") == "text_delta":
            return "text", delta.get("text", "")
    elif d.get("type") == "result":
        if d.get("is_error") or d.get("subtype") != "success":
            return "failed", explain(d.get("result") or "")
        return "done", None
    return None


def explain(raw: str) -> str:
    low = raw.lower()
    if "/login" in low or "not logged in" in low or "authenticat" in low:
        return "Claude isn't signed in on this computer. Open a terminal, type claude, and sign in. Then try again."
    return raw or "Claude stopped before it answered. Try again."


def problem() -> str | None:
    """What stands in the way of using Claude, or None. Takes a moment, so call it from another thread."""
    try:
        p = _open(["auth", "status"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        out, _ = p.communicate(timeout=30)
        signed_in = json.loads(out).get("loggedIn") is True
    except FileNotFoundError:
        return NOT_INSTALLED
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return None  # can't tell, so the first question will show any problem
    return None if signed_in else explain("not logged in")
