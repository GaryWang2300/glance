"""What an answer draws on the screen: reading it, working out where it goes, and making the pictures. No windows here, so it can be tested directly."""
import math
from dataclasses import dataclass

MOST = 6
HELP = """
When it helps to show the user something in the picture, or they ask you to show, mark, circle or draw it, you can draw on their screen. End with up to 6 extra lines like these:
DRAW: circle, left, top, right, bottom, short label
DRAW: box, left, top, right, bottom, short label
DRAW: arrow, start x, start y, tip x, tip y, short label
DRAW: note, x, y, a few words
The numbers go from 0 to 1000 across and down the latest picture. Fit circles and boxes closely around the thing itself. An arrow's tip touches what it is about, and its start is in an empty spot nearby. \
Put notes in empty spots, so they don't cover anything the user needs to read. Labels can be left out, and are at most 6 words; notes at most 12. If the order matters, start labels with 1, 2, 3. \
Use as few as possible: usually one is enough, and most answers need none. The user sees the drawings instead of these lines, on top of the real window, and they fade by themselves. Always write a few words above them."""
Box = tuple[int, int, int, int]  # left, top, width, height


@dataclass(frozen=True)
class Mark:
    """Spots are fractions of the picture's width and height from the top left. A note only uses the first one."""
    kind: str
    start: tuple[float, float]
    end: tuple[float, float]
    label: str = ""


def find_marks(text: str) -> list[Mark]:
    found = []
    for line in text.split("\n"):
        if line.startswith("DRAW:"):
            found.append(read(line[5:]))
        elif line.startswith("POINT:"):
            found.append(read("box," + line[6:]))
    return [m for m in found if m][:MOST]


def read(line: str) -> Mark | None:
    kind, _, rest = line.partition(",")
    kind = kind.strip().lower()
    if kind not in ("circle", "box", "arrow", "note"):
        return None
    count = 2 if kind == "note" else 4
    parts = [p.strip() for p in rest.split(",", count)]
    try:
        n = [float(p) for p in parts[:count]]
    except ValueError:
        return None
    if len(n) != count or not all(0 <= v <= 1000 for v in n):
        return None
    label = parts[count].strip("\"“”")[:120 if kind == "note" else 60] if len(parts) > count else ""
    start = (n[0] / 1000, n[1] / 1000)
    end = (n[2] / 1000, n[3] / 1000) if count == 4 else start
    if kind in ("circle", "box") and not (end[0] > start[0] and end[1] > start[1]) or kind == "arrow" and start == end or kind == "note" and not label:
        return None
    return Mark(kind, start, end, label)


@dataclass
class Placed:
    """A mark with its place on the screen worked out."""
    kind: str
    label: str
    shape: Box | None = None  # around the target of a box or circle
    tail: tuple[int, int] = (0, 0)
    tip: tuple[int, int] = (0, 0)
    tag: Box | None = None


def touch(a: Box, b: Box) -> bool:
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


def place(marks: list[Mark], frame: Box, screen: Box, measure) -> list[Placed]:
    """measure(label) gives a label's width and height. Each label takes the first spot that is on the screen and clear of the other marks."""
    out, taken = [], []
    for m in marks:
        (ax, ay), (bx, by) = ((round(frame[0] + x * frame[2]), round(frame[1] + y * frame[3])) for x, y in (m.start, m.end))
        p = Placed(m.kind, m.label, tail=(ax, ay), tip=(bx, by))
        if m.kind in ("box", "circle"):
            # A circle needs more room, or it would cut through the corners of what it's around.
            dx, dy = (5, 5) if m.kind == "box" else (round(8 + (bx - ax) * 0.1), round(7 + (by - ay) * 0.2))
            p.shape = (ax - dx, ay - dy, bx - ax + 2 * dx, by - ay + 2 * dy)
            taken.append(p.shape)
        elif m.kind == "arrow":
            taken.append((bx - 12, by - 12, 24, 24))
        out.append(p)
    for p in out:
        if not p.label:
            continue
        w, h = measure(p.label)
        (tx, ty), (x2, y2) = p.tail, p.tip
        if p.shape:
            x, y, sw, sh = p.shape
            left = x if p.kind == "box" else x + (sw - w) // 2
            spots = [(left, y - h - 6), (left, y + sh + 6), (x + sw + 8, y + (sh - h) // 2), (x - w - 8, y + (sh - h) // 2)]
        elif p.kind == "arrow":
            over, under = (tx - w // 2, ty - h - 3), (tx - w // 2, ty + 3)
            beside = (tx - w - 4 if x2 > tx else tx + 4, ty - h // 2)
            spots = [over, beside, under] if y2 > ty else [under, beside, over]
        else:
            spots = [(tx, ty), (tx, ty + h + 6), (tx, ty - h - 6)]
        inside = [(min(max(x, screen[0] + 6), screen[0] + screen[2] - w - 6), min(max(y, screen[1] + 6), screen[1] + screen[3] - h - 6), w, h) for x, y in spots]
        p.tag = next((s for s in inside if not any(touch(s, t) for t in taken)), inside[0])
        taken.append(p.tag)
    return out


LINE, EDGE = 4, 7  # the colored line, and the thin white edge that keeps it visible on any background


def picture(p: Placed, color: str):
    """The line itself: its place, the picture, and a mask that says which dots belong to it."""
    from PIL import Image, ImageDraw

    if p.shape:
        x, y, w, h = p.shape
    else:
        points = curve(p.tail, p.tip)
        x, y = min(a for a, _ in points), min(b for _, b in points)
        w, h = max(a for a, _ in points) - x, max(b for _, b in points) - y
    x, y, w, h = math.floor(x) - 6, math.floor(y) - 6, math.ceil(w) + 13, math.ceil(h) + 13
    n = 3 if w * h < 700_000 else 1  # drawn bigger, then shrunk, so it looks smooth
    image, mask = Image.new("RGB", (w * n, h * n), "white"), Image.new("L", (w * n, h * n), 0)
    for canvas, ink, wide in ((ImageDraw.Draw(mask), 255, EDGE), (ImageDraw.Draw(image), color, LINE)):
        if p.shape:
            # Pillow draws the line inward from the corners given, so go half a line out.
            a, b, half = (p.shape[0] - x) * n, (p.shape[1] - y) * n, wide * n / 2
            corners = (a - half, b - half, a + p.shape[2] * n + half, b + p.shape[3] * n + half)
            if p.kind == "circle":
                canvas.ellipse(corners, outline=ink, width=wide * n)
            else:
                canvas.rounded_rectangle(corners, 9 * n, outline=ink, width=wide * n)
        else:
            dots = [((a - x) * n, (b - y) * n) for a, b in points]
            r = wide * n / 2
            for line in (dots[:-3], dots[-3:]):  # the curve, then the head
                canvas.line(line, fill=ink, width=wide * n, joint="curve")
                for a, b in (line[0], line[-1]):
                    canvas.ellipse((a - r, b - r, a + r, b + r), fill=ink)
    size = (w, h)
    return (x, y, w, h), image.resize(size, Image.Resampling.BOX), mask.resize(size, Image.Resampling.BOX).point(lambda v: 255 if v > 127 else 0)


def curve(tail, tip) -> list[tuple[float, float]]:
    """A gently bent line, then the three points of its head."""
    dx, dy = tip[0] - tail[0], tip[1] - tail[1]
    long = max(1.0, math.hypot(dx, dy))
    bend = min(28.0, long * 0.15)
    mx, my = (tail[0] + tip[0]) / 2 - dy / long * bend, (tail[1] + tip[1]) / 2 + dx / long * bend
    points = [((1 - t) ** 2 * tail[0] + 2 * t * (1 - t) * mx + t * t * tip[0], (1 - t) ** 2 * tail[1] + 2 * t * (1 - t) * my + t * t * tip[1])
              for t in (i / 24 for i in range(25))]
    angle, head = math.atan2(tip[1] - my, tip[0] - mx), min(16.0, max(8.0, long * 0.3))
    side = lambda turn: (tip[0] - head * math.cos(angle + turn), tip[1] - head * math.sin(angle + turn))
    return [*points, side(0.5), (float(tip[0]), float(tip[1])), side(-0.5)]


def rows(mask) -> list[Box]:
    """The mask as rectangles, which is how Linux takes the shape of a window."""
    import numpy as np

    out, open_runs = [], {}
    dots = np.asarray(mask) > 0
    for y in range(dots.shape[0] + 1):
        runs = set()
        if y < dots.shape[0]:
            edges = np.flatnonzero(np.diff(np.concatenate([[0], dots[y].astype(np.int8), [0]])))
            runs = {(int(a), int(b)) for a, b in zip(edges[::2], edges[1::2])}
        for run in [r for r in open_runs if r not in runs]:
            top = open_runs.pop(run)
            out.append((run[0], top, run[1] - run[0], y - top))
        for run in runs:
            open_runs.setdefault(run, y)
    return out
