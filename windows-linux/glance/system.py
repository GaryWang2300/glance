"""What each system does differently: the window in front, pictures of the screen, and shortcuts."""
import io
import os
import shutil
import subprocess
import sys
import threading
from dataclasses import dataclass

from .settings import parse_shortcut

LONGEST_SIDE = 2000
Frame = tuple[int, int, int, int]  # left, top, width, height


@dataclass
class Shot:
    """A picture of the screen. It is only ever kept in memory."""
    image: object
    picture: tuple[bytes, str]
    frame: Frame | None = None
    window: int | None = None


def encode(image) -> tuple[bytes, str]:
    """PNG keeps small text sharp. Very large pictures switch to JPEG so Claude accepts them."""
    small = image.convert("RGB")
    small.thumbnail((LONGEST_SIDE, LONGEST_SIDE))
    out = io.BytesIO()
    small.save(out, "PNG")
    if out.tell() < 3_500_000:
        return out.getvalue(), "image/png"
    out = io.BytesIO()
    small.save(out, "JPEG", quality=80)
    return out.getvalue(), "image/jpeg"


def overlap(a: Frame, b: Frame) -> Frame | None:
    left, top = max(a[0], b[0]), max(a[1], b[1])
    right, bottom = min(a[0] + a[2], b[0] + b[2]), min(a[1] + a[3], b[1] + b[3])
    return (left, top, right - left, bottom - top) if right > left and bottom > top else None


class Windows:
    can_see = True

    def __init__(self):
        import ctypes
        from ctypes import wintypes as w

        self.c, self.w = ctypes, w
        self.u, self.d = ctypes.WinDLL("user32", use_last_error=True), ctypes.WinDLL("dwmapi")
        self.k = ctypes.WinDLL("kernel32", use_last_error=True)
        for lib, name, result, args in [
            (self.u, "GetForegroundWindow", w.HWND, []),
            (self.u, "GetWindowThreadProcessId", w.DWORD, [w.HWND, ctypes.POINTER(w.DWORD)]),
            (self.u, "GetClassNameW", ctypes.c_int, [w.HWND, w.LPWSTR, ctypes.c_int]),
            (self.u, "IsWindowVisible", w.BOOL, [w.HWND]),
            (self.u, "IsIconic", w.BOOL, [w.HWND]),
            (self.u, "GetSystemMetrics", ctypes.c_int, [ctypes.c_int]),
            (self.u, "RegisterHotKey", w.BOOL, [w.HWND, ctypes.c_int, w.UINT, w.UINT]),
            (self.u, "GetMessageW", w.BOOL, [ctypes.POINTER(w.MSG), w.HWND, w.UINT, w.UINT]),
            (self.u, "PostThreadMessageW", w.BOOL, [w.DWORD, w.UINT, w.WPARAM, w.LPARAM]),
            (self.u, "OpenInputDesktop", w.HANDLE, [w.DWORD, w.BOOL, w.DWORD]),
            (self.u, "CloseDesktop", w.BOOL, [w.HANDLE]),
            (self.d, "DwmGetWindowAttribute", ctypes.c_long, [w.HWND, w.DWORD, w.LPVOID, w.DWORD]),
            (self.k, "GetCurrentThreadId", w.DWORD, []),
            (self.k, "CreateMutexW", w.HANDLE, [w.LPVOID, w.BOOL, w.LPCWSTR]),
        ]:
            f = getattr(lib, name)
            f.restype, f.argtypes = result, args
        self.thread, self.thread_id = None, 0

    def only_copy(self) -> bool:
        self.mutex = self.k.CreateMutexW(None, False, "GlanceHelper")
        return self.c.get_last_error() != 183  # already exists

    def locked(self) -> bool:
        """While the lock screen is up, apps can't open the desktop that gets your keys."""
        desktop = self.u.OpenInputDesktop(0, False, 0x0100)
        if desktop:
            self.u.CloseDesktop(desktop)
        return not desktop

    def front_window(self) -> int | None:
        """None if it's the desktop, the taskbar or Glance itself."""
        window = self.u.GetForegroundWindow()
        if not window:
            return None
        pid, name = self.w.DWORD(), self.c.create_unicode_buffer(64)
        self.u.GetWindowThreadProcessId(window, self.c.byref(pid))
        self.u.GetClassNameW(window, name, 64)
        return None if pid.value == os.getpid() or name.value in ("Progman", "WorkerW", "Shell_TrayWnd") else window

    def frame(self, window: int) -> Frame | None:
        """The window's place right now, or None if it's closed or hidden."""
        if not self.u.IsWindowVisible(window) or self.u.IsIconic(window):
            return None
        r = self.w.RECT()  # without the invisible borders that Windows adds
        if self.d.DwmGetWindowAttribute(window, 9, self.c.byref(r), self.c.sizeof(r)):
            return None
        return overlap((r.left, r.top, r.right - r.left, r.bottom - r.top), self.screen())

    def screen(self) -> Frame:
        """All screens together."""
        return tuple(self.u.GetSystemMetrics(n) for n in (76, 77, 78, 79))

    def grab(self):
        from PIL import ImageGrab

        return ImageGrab.grab(all_screens=True)

    def set_shortcuts(self, wanted: dict[str, str], pressed) -> list[str]:
        """Calls pressed(name) from another thread. Returns the ones another app already uses."""
        if self.thread:
            self.u.PostThreadMessageW(self.thread_id, 0x0012, 0, 0)  # quit, which also frees the shortcuts
            self.thread.join(2)
        taken, ready = [], threading.Event()

        def listen():
            self.thread_id = self.k.GetCurrentThreadId()
            names = {}
            for number, (name, text) in enumerate(wanted.items(), 1):
                if not (parsed := parse_shortcut(text)):
                    continue
                mods, key = parsed
                code = 0x6F + int(key[1:]) if len(key) > 1 else ord(key.upper())
                flags = 0x4000 | sum({"alt": 1, "ctrl": 2, "shift": 4}[m] for m in mods)
                if self.u.RegisterHotKey(None, number, flags, code):
                    names[number] = name
                else:
                    taken.append(text)
            message = self.w.MSG()
            self.u.PeekMessageW(self.c.byref(message), None, 0, 0, 0)  # makes sure a later quit can arrive
            ready.set()
            while self.u.GetMessageW(self.c.byref(message), None, 0, 0) > 0:
                if message.message == 0x0312 and message.wParam in names:
                    pressed(names[message.wParam])

        self.thread = threading.Thread(target=listen, daemon=True)
        self.thread.start()
        ready.wait(2)
        return taken


class X11:
    can_see = True

    def __init__(self):
        from Xlib import display

        self.display = display.Display()
        self.root = self.display.screen().root
        self.stop = None

    def only_copy(self) -> bool:
        return lock_file()

    def locked(self) -> bool:
        return session_locked()

    def _property(self, window, name):
        from Xlib import X

        found = window.get_full_property(self.display.intern_atom(name), X.AnyPropertyType)
        return found.value if found else None

    def front_window(self) -> int | None:
        from Xlib import error

        try:
            active = self._property(self.root, "_NET_ACTIVE_WINDOW")
            if not active or not active[0]:
                return None
            window = self.display.create_resource_object("window", active[0])
            names, pid = window.get_wm_class() or (), self._property(window, "_NET_WM_PID")
            kind = self._property(window, "_NET_WM_WINDOW_TYPE")
            desktop = [self.display.intern_atom(f"_NET_WM_WINDOW_TYPE_{n}") for n in ("DESKTOP", "DOCK")]
            if "Glance" in names or pid and pid[0] == os.getpid() or kind and kind[0] in desktop:
                return None
            return active[0]
        except error.XError:
            return None

    def frame(self, window: int) -> Frame | None:
        from Xlib import X, error

        try:
            w = self.display.create_resource_object("window", window)
            if w.get_attributes().map_state != X.IsViewable:
                return None
            size, place = w.get_geometry(), self.root.translate_coords(w, 0, 0)
            return overlap((place.x, place.y, size.width, size.height), self.screen())
        except error.XError:
            return None

    def screen(self) -> Frame:
        size = self.root.get_geometry()
        return 0, 0, size.width, size.height

    def grab(self):
        from PIL import ImageGrab

        return ImageGrab.grab(xdisplay=os.environ["DISPLAY"])

    def set_shortcuts(self, wanted: dict[str, str], pressed) -> list[str]:
        """Calls pressed(name) from another thread. Returns the ones another app already uses."""
        import select

        from Xlib import X, XK, display, error

        if self.stop:
            self.stop()
        d = display.Display()
        root, names, taken = d.screen().root, {}, []
        masks = {"ctrl": X.ControlMask, "alt": X.Mod1Mask, "shift": X.ShiftMask}
        locks = [0, X.LockMask, X.Mod2Mask, X.LockMask | X.Mod2Mask]  # so Caps Lock and Num Lock don't matter
        for name, text in wanted.items():
            if not (parsed := parse_shortcut(text)):
                continue
            mods, key = parsed
            code, mask = d.keysym_to_keycode(XK.string_to_keysym(key.upper() if len(key) > 1 else key)), sum(masks[m] for m in mods)
            refused = error.CatchError(error.BadAccess)
            for lock in locks:
                root.grab_key(code, mask | lock, False, X.GrabModeAsync, X.GrabModeAsync, onerror=refused)
            d.sync()
            if refused.get_error():
                taken.append(text)
            else:
                names[code, mask] = name
        reader, writer = os.pipe()
        relevant = sum(masks.values())

        def listen():
            down = set()
            while reader not in select.select([d, reader], [], [])[0]:
                while d.pending_events():
                    event = d.next_event()
                    if event.type == X.KeyPress and (name := names.get((event.detail, event.state & relevant))):
                        if event.detail not in down:
                            down.add(event.detail)
                            pressed(name)
                    elif event.type == X.KeyRelease:
                        down.discard(event.detail)
            d.close()  # also frees the shortcuts
            os.close(reader)

        thread = threading.Thread(target=listen, daemon=True)
        thread.start()

        def stop():
            os.close(writer)  # wakes the listener
            thread.join(2)

        self.stop = stop
        return taken


class Wayland:
    """Wayland doesn't let apps look at the screen or watch for shortcuts, so pictures come from the clipboard."""
    can_see = False

    def only_copy(self) -> bool:
        return lock_file()

    def locked(self) -> bool:
        return session_locked()

    def front_window(self):
        return None

    def frame(self, window):
        return None

    def set_shortcuts(self, wanted, pressed):
        return []

    def copied_picture(self):
        from PIL import Image

        if not shutil.which("wl-paste"):
            raise OSError("Install wl-clipboard first, then try again.")
        r = subprocess.run(["wl-paste", "--type", "image/png"], capture_output=True, timeout=10)
        if r.returncode or not r.stdout:
            raise OSError("There's no copied picture. Take a screenshot with your system's tool and copy it, then try again.")
        return Image.open(io.BytesIO(r.stdout))


def session_locked() -> bool:
    """What the desktop tells Linux about its lock screen. False if it doesn't say."""
    session = os.environ.get("XDG_SESSION_ID")
    if not session or not shutil.which("loginctl"):
        return False
    try:
        r = subprocess.run(["loginctl", "show-session", session, "-p", "LockedHint", "--value"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return False
    return r.stdout.strip() == "yes"


def lock_file() -> bool:
    """Held until Glance quits, however it quits."""
    import fcntl

    from .settings import folder

    global _lock
    folder().mkdir(parents=True, exist_ok=True, mode=0o700)
    _lock = open(folder() / "running.lock", "w")
    try:
        fcntl.flock(_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return False
    return True


def current():
    if sys.platform == "win32":
        return Windows()
    if sys.platform.startswith("linux"):
        return Wayland() if os.environ.get("XDG_SESSION_TYPE") == "wayland" else X11()
    raise SystemExit("This version is for Windows and Linux. On a Mac, use the app in the main folder.")
