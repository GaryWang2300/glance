"""Settings, kept in one JSON file that only this user account needs to read."""
import json
import os
import sys
import time
from dataclasses import asdict, dataclass, field, fields
from pathlib import Path

MODELS = {"haiku": "Claude Haiku (fastest)", "sonnet": "Claude Sonnet (balanced)", "opus": "Claude Opus (strongest, uses your limits faster)"}
STYLES = {"steps": "Answer plus steps", "hints": "Hints first", "answer": "Just the answer"}
CHOICES = {"model": MODELS, "help_style": STYLES}


@dataclass
class Settings:
    model: str = "sonnet"
    help_style: str = "steps"
    extra: str = ""
    name: str = "Athena"
    answer_right_away: bool = True
    new_chat_each_time: bool = True
    point: bool = True
    show_button: bool = True
    listen: bool = False  # an open microphone should be someone's own choice
    show_bar: bool = True
    button_spot: list = field(default_factory=list)
    window_shortcut: str = "Ctrl+Alt+G"
    area_shortcut: str = "Ctrl+Alt+R"


def parse_shortcut(text: str) -> tuple[frozenset, str] | None:
    """"Ctrl+Alt+G" to its parts. None if it's off or can't be used."""
    *mods, key = [p.strip().lower() for p in text.split("+")]
    is_function = key[:1] == "f" and key[1:].isdigit() and 1 <= int(key[1:]) <= 12
    if not is_function and not (len(key) == 1 and key.isascii() and key.isalnum()):
        return None
    if not set(mods) <= {"ctrl", "alt", "shift"} or not is_function and not {"ctrl", "alt"} & set(mods):
        return None  # plain letters would make normal typing impossible
    return frozenset(mods), key


def decode(saved) -> tuple[Settings, list[str]]:
    """Reads each setting on its own, so one bad value never loses the rest."""
    result, problems = Settings(), []
    if not isinstance(saved, dict):
        return result, ["file"]
    for f in fields(Settings):
        if f.name not in saved:
            continue
        value = saved[f.name]
        good = type(value) is type(getattr(result, f.name)) and value in CHOICES.get(f.name, [value])
        if f.name == "button_spot" and good:
            good = value == [] or len(value) == 2 and all(type(v) is int for v in value)
        if good:
            setattr(result, f.name, value)
        else:
            problems.append(f.name)
    return result, problems


def folder() -> Path:
    if custom := os.environ.get("GLANCE_HOME"):
        return Path(custom)
    if sys.platform == "win32":
        return Path(os.environ.get("APPDATA") or Path.home() / "AppData/Roaming") / "Glance"
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "glance"


def load(path: Path | None = None) -> Settings:
    path = path or folder() / "settings.json"
    try:
        data = path.read_bytes()
    except FileNotFoundError:
        return Settings()
    try:
        saved = json.loads(data.decode("utf-8-sig"))  # Notepad may add a byte order mark
    except ValueError:
        saved = None
    settings, problems = decode(saved)
    if problems:
        path.with_name(f"settings.backup-{time.time_ns()}.json").write_bytes(data)
    return settings


def save(settings: Settings, path: Path | None = None) -> None:
    path = path or folder() / "settings.json"
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temp = path.with_suffix(".tmp")
    with open(os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump(asdict(settings), f, indent=2, ensure_ascii=False)
    os.replace(temp, path)


def log(message: str) -> None:
    """Never pass questions, answers or spoken words to this."""
    path = folder() / "glance.log"
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.exists() and path.stat().st_size > 1_000_000:
        path.unlink()
    with open(path, "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {message}\n")
