"""Runs the real app with a stand-in for Claude, and checks what it sends and where it points.

It takes over the mouse and keyboard, so don't run it on a computer in use.
Use: python tests/e2e.py <folder for screenshots>
"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from PIL import Image, ImageGrab

WINDOWS = sys.platform == "win32"
if WINDOWS:
    import ctypes

    ctypes.WinDLL("shcore").SetProcessDpiAwareness(2)
from pynput.keyboard import Controller as Keyboard, Key, KeyCode
from pynput.mouse import Button, Controller as Mouse

HERE, SHOTS = Path(__file__).resolve().parent, Path(sys.argv[1])
sys.path.insert(0, str(HERE))
from say import say

TEMP = Path(tempfile.mkdtemp())
GLANCE = str(Path(sys.executable).with_name("glance"))
ACCENT = (0x6C, 0x8C, 0xFF)
keyboard, mouse, failed, processes = Keyboard(), Mouse(), [], []


def check(name, ok, details=""):
    print(("ok    " if ok else "FAIL  ") + name + ("" if ok else f"\n      {details}"), flush=True)
    if not ok:
        failed.append(name)


def wait_for(get, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        if value := get():
            return value
        time.sleep(0.1)
    return get()


def screen():
    return ImageGrab.grab(xdisplay=None if WINDOWS else os.environ["DISPLAY"]).convert("RGB")


def screenshot(name):
    SHOTS.mkdir(parents=True, exist_ok=True)
    screen().save(SHOTS / f"{sys.platform}-{name}.png")


def close(a, b, by=24):
    return all(abs(x - y) <= by for x, y in zip(a, b))


class App:
    def __init__(self, name, **env):
        self.home, self.out = TEMP / name, TEMP / f"{name}-claude"
        self.home.mkdir()
        self.out.mkdir()
        self.env = os.environ | {"GLANCE_HOME": str(self.home), "GLANCE_TEST_CLAUDE": json.dumps([sys.executable, str(HERE / "stand_in.py"), str(self.out)]),
                                 "ANTHROPIC_API_KEY": "must-not-arrive"} | env
        self.process = subprocess.Popen([GLANCE], env=self.env)
        processes.append(self.process)
        log = self.home / "glance.log"
        if not wait_for(lambda: log.exists() and "claude: ready" in log.read_text(), 60):
            sys.exit("Glance didn't start: " + (log.read_text() if log.exists() else "no log"))

    def message(self, number, seconds=20):
        path = self.out / f"{number}.message"
        wait_for(path.exists, seconds)
        if not path.exists():
            return {"text": "nothing arrived", "pid": 0}, None
        picture = self.out / f"{number}.png"
        return json.loads(path.read_text(encoding="utf-8")), Image.open(picture) if picture.exists() else None


def shortcut(letter):
    with keyboard.pressed(Key.ctrl_l), keyboard.pressed(Key.alt_l):
        time.sleep(0.05)
        # By number, because pynput sends plain letters straight to the window on Linux, which skips shortcuts.
        keyboard.tap(KeyCode.from_vk(ord(letter.upper() if WINDOWS else letter)))


def drag(start, end):
    mouse.position = start
    time.sleep(0.2)
    mouse.press(Button.left)
    for i in range(1, 11):
        mouse.position = tuple(round(a + (b - a) * i / 10) for a, b in zip(start, end))
        time.sleep(0.03)
    mouse.release(Button.left)


def click(x, y, hold=0.05):
    mouse.position = (x, y)
    time.sleep(0.2)
    mouse.press(Button.left)
    time.sleep(hold)
    mouse.release(Button.left)


def main():
    app = App("main", GLANCE_TEST_WAV=say("Hey Athena, what color is the square?", str(TEMP / "voice.wav")))
    time.sleep(1)
    screenshot("start")
    out = TEMP / "target.json"
    processes.append(subprocess.Popen([sys.executable, str(HERE / "target.py"), str(out)]))
    wait_for(out.exists)
    target = lambda: json.loads(out.read_text())
    time.sleep(1.5)
    x, y, w, h = target()["patch"]
    title = lambda: click(x + w + 60, y + h + 30)  # an empty part of the target, to bring it to the front

    # The window
    shortcut("g")
    sent, picture = app.message(0)
    check("the shortcut sends a picture", picture is not None and sent["text"].startswith("Help me"), sent)
    if picture:
        rgb = picture.convert("RGB")
        check("it's only that window", 500 <= picture.width <= 560 and 290 <= picture.height <= 350, picture.size)
        colors = {c for n, c in rgb.getcolors(1 << 24)}
        check("Glance isn't in it", not any(close(c, ACCENT, 6) for c in colors))
    check("the app in front doesn't get the shortcut", "g" not in target()["keys"], target()["keys"])
    time.sleep(1.5)
    screenshot("pointing")
    now = screen()
    sides = {"left": [(x - d, y + h // 2) for d in range(4, 10)], "right": [(x + w + d, y + h // 2) for d in range(3, 9)],
             "top": [(x + w // 2, y - d) for d in range(4, 10)], "bottom": [(x + w // 2, y + h + d) for d in range(3, 9)]}
    missing = [s for s, spots in sides.items() if not any(close(now.getpixel(p), ACCENT) for p in spots)]
    check("the box is drawn around the right spot", not missing, f"missing sides: {missing}")

    # Follow-ups. The chat has the keyboard now.
    keyboard.type("why")
    keyboard.tap(Key.enter)
    second, _ = app.message(1)
    check("a follow-up goes to the same session", second["text"] == "why" and second["pid"] == sent["pid"], second)
    time.sleep(1)
    keyboard.type("wait forever")
    keyboard.tap(Key.enter)
    app.message(2)
    time.sleep(0.5)
    keyboard.tap(Key.esc)
    time.sleep(1)
    beat = app.out / "beat"
    beats = lambda: beat.stat().st_size if beat.exists() else 0
    size = beats()
    time.sleep(1)
    check("Esc really stops Claude", 0 < size == beats())
    if not app.message(0, 0)[0]["pid"]:
        return  # nothing below can work
    environment = (app.out / "environment.txt").read_text().upper()
    check("an API key is never passed on", "ANTHROPIC" not in environment and "PATH" in environment)
    arguments = json.loads((app.out / "arguments.json").read_text(encoding="utf-8"))
    check("Claude gets no tools", arguments[arguments.index("--tools") + 1] == "" and "--strict-mcp-config" in arguments, arguments)

    # An area
    title()
    time.sleep(0.6)
    shortcut("r")
    time.sleep(1.5)
    screenshot("area")
    drag((x + 10, y + 10), (x + 110, y + 60))
    _, picture = app.message(3)
    check("an area sends just that area", picture is not None and abs(picture.width - 100) <= 3 and abs(picture.height - 50) <= 3
          and close(picture.convert("RGB").getpixel((50, 25)), (255, 0, 0)), picture and picture.size)
    time.sleep(1)

    # The floating button, at its first place
    width, height = screen().size
    star = (width - 62 + 23, height // 2 - 44 + 22)
    title()
    time.sleep(0.6)
    click(*star)
    _, picture = app.message(4)
    check("the floating button sends the window", picture is not None and 500 <= picture.width <= 560, picture and picture.size)
    time.sleep(1.5)
    title()
    time.sleep(0.6)
    click(*star, hold=1.5)
    spoken, picture = app.message(5, 90)
    check("holding it sends your words", spoken["text"].lower().startswith("what color is the square"), spoken)
    check("with a picture", picture is not None)
    time.sleep(1.5)
    screenshot("talked")

    again = subprocess.run([GLANCE], env=app.env, capture_output=True, timeout=60)
    check("a second copy won't start", again.returncode == 1, again)
    log = (app.home / "glance.log").read_text().lower()
    check("the log has no questions or answers", not any(word in log for word in ("why", "color", "square", "done")), log)
    if not WINDOWS:
        app.process.terminate()
        app.process.wait()
        wayland()


def wayland():
    """With a stand-in for its clipboard tool. This doesn't test a real Wayland desktop."""
    tools = TEMP / "tools"
    tools.mkdir()
    Image.new("RGB", (300, 200), "red").save(TEMP / "copied.png")
    (tools / "wl-paste").write_text(f"#!/bin/sh\ncat {TEMP / 'copied.png'}\n")
    (tools / "wl-paste").chmod(0o755)
    app = App("wayland", XDG_SESSION_TYPE="wayland", PATH=f"{tools}:{os.environ['PATH']}")
    time.sleep(1.5)
    width, height = screen().size
    click(width - 480 + 70, (height - 700) // 2 + 50)
    _, picture = app.message(0)
    check("Wayland mode sends a copied picture", picture is not None and picture.size == (300, 200), picture and picture.size)
    time.sleep(1)
    screenshot("wayland")


try:
    main()
finally:
    try:
        screenshot("end")
    finally:
        for p in processes:
            p.kill()
        if failed or sys.exc_info()[0]:
            for log in TEMP.glob("*/glance.log"):
                print(f"--- {log.parent.name}\n{log.read_text()}")
            if not WINDOWS:
                print(subprocess.run(["xwininfo", "-root", "-tree"], capture_output=True, text=True).stdout)
print("SOME FAILED: " + ", ".join(failed) if failed else "ALL PASSED")
sys.exit(bool(failed))
