"""Reads the parts of an answer: Markdown, and the line that says where to point. Also takes the name off spoken words."""
import re
from dataclasses import dataclass


@dataclass(frozen=True)
class Pointer:
    """A spot in the picture, as fractions of its width and height from the top left."""
    left: float
    top: float
    right: float
    bottom: float
    label: str

    def on_screen(self, frame: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
        """Left, top, width and height, inside a frame given the same way."""
        x, y, w, h = frame
        return (round(x + self.left * w), round(y + self.top * h), round((self.right - self.left) * w), round((self.bottom - self.top) * h))


def find_pointer(text: str) -> Pointer | None:
    line = next((x for x in reversed(text.split("\n")) if x.startswith("POINT:")), None)
    if line is None:
        return None
    parts = [p.strip() for p in line[6:].split(",", 4)]
    try:
        n = [float(p) for p in parts[:4]]
    except ValueError:
        return None
    if len(n) != 4 or not all(0 <= v <= 1000 for v in n) or n[2] <= n[0] or n[3] <= n[1]:
        return None
    return Pointer(*(v / 1000 for v in n), parts[4][:60] if len(parts) > 4 else "")


def hide_pointer(text: str) -> str:
    """The answer without its POINT line, including one that is still being written."""
    lines = [x for x in text.split("\n") if not x.startswith(("POINT:", "DO:"))]
    if lines and len(lines[-1]) >= 2 and ("POINT:".startswith(lines[-1]) or "DO:".startswith(lines[-1])):
        lines.pop()
    return "\n".join(lines).strip()


def blocks(source: str) -> list[tuple]:
    """("heading", text), ("text", text), ("item", marker, text, depth), ("code", text) or ("rule",)."""
    out, paragraph, code = [], [], None

    def flush():
        if paragraph:
            out.append(("text", "\n".join(paragraph)))
            paragraph.clear()

    for raw in source.split("\n"):
        line = raw.strip()
        if line.startswith("```"):
            if code is None:
                flush()
                code = []
            else:
                out.append(("code", "\n".join(code)))
                code = None
        elif code is not None:
            code.append(raw)
        elif not line:
            flush()
        else:
            depth = min((len(raw) - len(raw.lstrip(" "))) // 2, 3)
            if m := re.match(r"#{1,6} +(.+)$", line):
                flush()
                out.append(("heading", m[1]))
            elif re.fullmatch(r"-{3,}|\*{3,}", line):
                flush()
                out.append(("rule",))
            elif m := re.match(r"[-*•] +(.+)$", line):
                flush()
                out.append(("item", "•", m[1], depth))
            elif m := re.match(r"(\d{1,3})[.)] +(.+)$", line):
                flush()
                out.append(("item", m[1] + ".", m[2], depth))
            else:
                paragraph.append(line)
    flush()
    if code is not None:
        out.append(("code", "\n".join(code)))  # still being written
    return out


INLINE = re.compile(r"`([^`\n]+)`|\*\*(.+?)\*\*|(?<![\w*])\*([^*\s](?:[^*\n]*[^*\s])?)\*(?![\w*])|!?\[([^\]\n]*)\]\([^)\n]*\)")


def inline(text: str) -> list[tuple[str, str]]:
    """Pieces of (text, look). Links become plain text, so nothing on screen can plant one for you to click."""
    out, at = [], 0
    for m in INLINE.finditer(text):
        if m.start() > at:
            out.append((text[at:m.start()], ""))
        look = {1: "code", 2: "bold", 3: "italic", 4: ""}[m.lastindex or 4]
        out.append((m[m.lastindex or 4] or "", look))
        at = m.end()
    if at < len(text):
        out.append((text[at:], ""))
    return out


def strip_name(text: str, name: str) -> str:
    """"Hey Athena, what's this?" becomes "what's this?"."""
    text, name = text.strip(), re.escape(name.strip())
    if not name:
        return text
    return re.sub(rf"^(?:(?:hey|hi|okay|ok|hello)[,.!]?\s+)?{name}\b[\s,.!?:]*", "", text, count=1, flags=re.IGNORECASE)
