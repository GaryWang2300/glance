"""Reads the Markdown in an answer. Also takes the name off spoken words."""
import re


HIDDEN = ("POINT:", "DRAW:", "DO:")


def hide_marks(text: str) -> str:
    """The answer without its drawing lines, including one that is still being written."""
    lines = [x for x in text.split("\n") if not x.startswith(HIDDEN)]
    if lines and len(lines[-1]) >= 2 and any(h.startswith(lines[-1]) for h in HIDDEN):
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
