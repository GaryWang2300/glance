"""Everything you see: the chat, the settings, the floating button, the area picker and the box that points at things."""
import sys
import time
import tkinter as tk
from tkinter import font, ttk

from .drawing import picture, place, rows, touch
from .settings import MODELS, STYLES
from .text import blocks, hide_marks, inline

BACK, FIELD, LINE, TEXT, SOFT, ACCENT, INK = "#17181C", "#24262C", "#3A3D46", "#F2F2F4", "#A9ADB8", "#6C8CFF", "#0E1016"
WINDOWS = sys.platform == "win32"
OFFSCREEN = -20000
KEY = "#010203"  # Windows leaves out dots of this color


def prepare(root) -> None:
    """Fonts and colors for every window."""
    base = font.nametofont("TkDefaultFont")
    family = "Segoe UI" if WINDOWS else base.actual("family")
    for name in ("TkDefaultFont", "TkTextFont"):
        font.nametofont(name).configure(family=family, size=10)
    font.nametofont("TkFixedFont").configure(size=10)
    look = ttk.Style(root)
    look.theme_use("clam")
    look.configure(".", background=BACK, foreground=TEXT, bordercolor=LINE, lightcolor=FIELD, darkcolor=FIELD, troughcolor=BACK, focuscolor=ACCENT,
                   font="TkDefaultFont")
    look.configure("Soft.TLabel", foreground=SOFT)
    look.configure("TButton", background=FIELD, padding=(12, 6), relief="flat")
    look.map("TButton", background=[("active", LINE)], foreground=[("disabled", SOFT)])
    look.configure("Main.TButton", background=ACCENT, foreground=INK, lightcolor=ACCENT, darkcolor=ACCENT, bordercolor=ACCENT)
    look.map("Main.TButton", background=[("active", "#8BA4FF")])
    look.configure("TCombobox", fieldbackground=FIELD, background=FIELD, arrowcolor=TEXT, padding=5)
    look.map("TCombobox", fieldbackground=[("readonly", FIELD)], foreground=[("readonly", TEXT)], selectbackground=[("readonly", FIELD)],
             selectforeground=[("readonly", TEXT)])
    look.configure("TEntry", fieldbackground=FIELD, insertcolor=TEXT, padding=5)
    look.configure("TCheckbutton", indicatorbackground=FIELD, indicatorforeground=BACK, padding=(0, 3))
    look.map("TCheckbutton", background=[("active", BACK)], indicatorbackground=[("selected", ACCENT)])
    look.configure("TScrollbar", background=LINE, arrowcolor=SOFT, bordercolor=BACK, troughcolor=BACK)
    root.option_add("*TCombobox*Listbox.background", FIELD)
    root.option_add("*TCombobox*Listbox.foreground", TEXT)


def move(w, place: str) -> None:
    """Moves a window right away. Tk normally waits, and forgets the move if the system reports the old place first."""
    w.geometry(place)
    w.update_idletasks()


def style(w, extra: int) -> None:
    """Adds to a window's extended style. Windows only."""
    import ctypes
    from ctypes import wintypes as t

    u = ctypes.WinDLL("user32")
    u.GetParent.restype, u.GetParent.argtypes = t.HWND, [t.HWND]
    u.GetWindowLongPtrW.restype, u.GetWindowLongPtrW.argtypes = ctypes.c_ssize_t, [t.HWND, ctypes.c_int]
    u.SetWindowLongPtrW.restype, u.SetWindowLongPtrW.argtypes = ctypes.c_ssize_t, [t.HWND, ctypes.c_int, ctypes.c_ssize_t]
    window = u.GetParent(w.winfo_id())
    u.SetWindowLongPtrW(window, -20, u.GetWindowLongPtrW(window, -20) | extra)


def bare(root, **options) -> tk.Toplevel:
    """A borderless window on top of the others that never takes the keyboard from the app in use."""
    w = tk.Toplevel(root, class_="Glance", **options)
    w.overrideredirect(True)
    w.attributes("-topmost", True)
    move(w, f"+{OFFSCREEN}+{OFFSCREEN}")
    if WINDOWS:
        style(w, 0x08000000 | 0x00000080)  # no activate, tool window
    return w


def text_box(parent, height, **options) -> tk.Text:
    return tk.Text(parent, width=1, height=height, bg=FIELD, fg=TEXT, insertbackground=TEXT, relief="flat", padx=10, pady=8, wrap="word",
                   highlightthickness=1, highlightbackground=LINE, highlightcolor=ACCENT, font="TkTextFont", undo=True, **options)


def style_answers(page: tk.Text) -> None:
    family, size, t = font.nametofont("TkTextFont").actual("family"), 10, page.tag_configure
    t("you", foreground=SOFT, spacing1=14)
    t("heading", font=(family, size + 1, "bold"), spacing1=10)
    t("bold", font=(family, size, "bold"))
    t("italic", font=(family, size, "italic"))
    t("code", font="TkFixedFont", background=FIELD)
    t("block", font="TkFixedFont", background=FIELD, lmargin1=10, lmargin2=10, wrap="char")
    t("soft", foreground=SOFT)
    for depth in range(4):
        t(f"item{depth}", lmargin1=8 + 18 * depth, lmargin2=30 + 18 * depth, tabs=(30 + 18 * depth,))


def write_answer(page: tk.Text, text: str) -> None:
    def line(before, words, tag):
        page.insert("end", before, tag)
        for piece, look in inline(words):
            page.insert("end", piece, (tag, look) if look else (tag,))
        page.insert("end", "\n", tag)

    for kind, *parts in blocks(text):
        if kind == "rule":
            page.insert("end", "\n")
        elif kind == "code":
            page.insert("end", parts[0] + "\n", "block")
        elif kind == "item":
            marker, words, depth = parts
            line(f"{marker}\t", words, f"item{depth}")
        else:
            line("", parts[0], kind)


class ChatWindow:
    def __init__(self, root, chat, do, can_see: bool):
        """`do` has the things the buttons start: window, area, copied, talk(on) and settings."""
        self.root, self.chat, self.photos = root, chat, {}
        self.notice, self.drawn, self.waiting = "", 0.0, None
        root.title("Glance")
        root.configure(bg=BACK)
        root.minsize(380, 420)
        x = root.winfo_screenwidth() - 480
        root.geometry(f"440x600+{max(0, x)}+{max(0, (root.winfo_screenheight() - 700) // 2)}")

        top = ttk.Frame(root, padding=(16, 14, 16, 10))
        top.pack(fill="x")
        if can_see:
            ttk.Button(top, text="This window", command=do.window, takefocus=False).pack(side="left")
            ttk.Button(top, text="Pick an area", command=do.area, takefocus=False).pack(side="left", padx=8)
        else:
            ttk.Button(top, text="Use copied picture", command=do.copied, takefocus=False).pack(side="left")
        ttk.Button(top, text="Settings", command=do.settings, takefocus=False).pack(side="right")

        # Packed before the answers, so a small window never hides it.
        bottom = ttk.Frame(root, padding=(16, 10, 16, 16))
        bottom.pack(side="bottom", fill="x")
        self.entry = text_box(bottom, 2)
        self.entry.pack(fill="x")
        self.entry.bind("<Return>", self._return)
        row = ttk.Frame(bottom)
        row.pack(fill="x", pady=(8, 0))
        self.talk = ttk.Button(row, text="Hold to talk", takefocus=False)
        self.talk.pack(side="left")
        self.talk.bind("<ButtonPress-1>", lambda _: do.talk(True))
        self.talk.bind("<ButtonRelease-1>", lambda _: do.talk(False))
        self.send = ttk.Button(row, text="Ask", style="Main.TButton", command=self._send, takefocus=False)
        self.send.pack(side="right")

        middle = ttk.Frame(root)
        middle.pack(fill="both", expand=True)
        self.page = tk.Text(middle, width=1, height=1, bg=BACK, fg=TEXT, relief="flat", highlightthickness=0, wrap="word", font="TkTextFont", cursor="arrow",
                            state="disabled", spacing1=2, spacing2=3, spacing3=4)
        bar = ttk.Scrollbar(middle, command=self.page.yview)
        bar.pack(side="right", fill="y")
        self.page.pack(side="left", fill="both", expand=True)
        self.page.configure(yscrollcommand=bar.set)
        self.page.bind("<Configure>", self._margins)
        root.bind("<Escape>", lambda _: chat.stop())

        style_answers(self.page)

    def _margins(self, event):
        # About 60 characters a line, so answers stay easy to read in a wide window.
        widest = font.nametofont("TkTextFont").measure("n" * 60)
        self.page.configure(padx=max(18, (event.width - widest) // 2))

    def _return(self, event):
        if event.state & 0x0001:  # Shift adds a line
            return None
        self._send()
        return "break"

    def _send(self):
        words = self.entry.get("1.0", "end").strip()
        if self.chat.busy and not words:
            self.chat.stop()
            return
        self.entry.delete("1.0", "end")
        self.notice = ""
        self.chat.submit(words)

    def changed(self):
        """Redraws soon, but not for every single word that arrives."""
        if self.waiting is None:
            wait = max(0, 60 - int((time.monotonic() - self.drawn) * 1000))
            self.waiting = self.root.after(wait, self._draw)

    def say(self, text):
        self.notice = text
        self.changed()

    def _draw(self):
        self.waiting, self.drawn = None, time.monotonic()
        chat, p = self.chat, self.page
        follow = p.yview()[1] > 0.98 or chat.busy and len(chat.messages[-1].text) < 40
        p.configure(state="normal")
        p.delete("1.0", "end")
        if not chat.messages and not chat.waiting and not self.notice:
            p.insert("end", "Ask about something on your screen, or type a question below.\n", "soft")
        for m in chat.messages:
            if m.mine:
                p.insert("end", m.text + "\n", "you")
                self._picture(m.shot)
            elif not m.text:
                p.insert("end", "Thinking\n", "soft")
            else:
                write_answer(p, hide_marks(m.text))
                if m.failed and m is chat.messages[-1]:
                    b = ttk.Button(p, text="Try again", command=chat.retry, takefocus=False, cursor="arrow")
                    p.window_create("end", window=b, pady=6)
                    p.insert("end", "\n")
        if chat.waiting:
            self._picture(chat.waiting)
            p.insert("end", "What do you want to know about this?\n", "soft")
        if self.notice:
            p.insert("end", self.notice + "\n", "soft")
        p.configure(state="disabled")
        if follow:
            p.see("end")
        self.send.configure(text="Stop" if chat.busy else "Ask")
        shown = {id(m.shot) for m in chat.messages if m.shot} | {id(chat.waiting)}
        self.photos = {k: v for k, v in self.photos.items() if k in shown}

    def _picture(self, shot):
        if not shot:
            return
        if id(shot) not in self.photos:
            from PIL import ImageTk

            small = shot.image.convert("RGB")
            small.thumbnail((240, 150))
            self.photos[id(shot)] = ImageTk.PhotoImage(small, master=self.root)
        self.page.image_create("end", image=self.photos[id(shot)], pady=4)
        self.page.insert("end", "\n")


class Bar:
    """A slim bar at the top of the screen: what Glance hears, thinks and answers. It never takes the keyboard."""
    WIDTH, MOST = 440, 14

    def __init__(self, root, chat, do):
        self.root, self.chat, self.do = root, chat, do
        self.shown, self.hearing, self.notice, self.idle, self.waiting = False, None, "", 0.0, None
        self.away = False  # while a picture is taken
        self.avoid = []  # drawings it must not cover
        self.w = bare(root, bg=LINE)
        f = tk.Frame(self.w, bg=BACK, padx=14, pady=10)
        f.pack(padx=1, pady=1)
        row = tk.Frame(f, bg=BACK)
        row.pack(fill="x")
        self.dot = tk.Canvas(row, width=12, height=12, bg=BACK, highlightthickness=0)
        self.light = self.dot.create_oval(1, 1, 11, 11, fill=ACCENT, outline="")
        self.dot.pack(side="left", padx=(0, 8))
        self.title = tk.Label(row, bg=BACK, fg=TEXT, anchor="w", justify="left")
        self.title.pack(side="left", fill="x", expand=True)
        for text, command in (("Close", self.close), ("Open chat", do.open)):
            ttk.Button(row, text=text, width=-5, command=command, takefocus=False).pack(side="right", padx=(8, 0))
        self.stop = ttk.Button(row, text="Stop", width=-5, command=chat.stop, takefocus=False)
        self.page = tk.Text(f, width=1, height=1, bg=BACK, fg=TEXT, relief="flat", highlightthickness=0, wrap="word", font="TkTextFont", cursor="arrow",
                            state="disabled", spacing1=2, spacing2=3, spacing3=4, takefocus=False)
        style_answers(self.page)
        self.strut = tk.Frame(f, bg=BACK, width=self.WIDTH - 30, height=0)
        self.strut.pack()
        self._tick()

    def show(self):
        self.shown, self.idle = True, 0.0
        self.changed()

    def close(self):
        self.shown, self.notice, self.hearing = False, "", None
        self.place()

    def step_aside(self, away):
        """For pictures of the screen."""
        self.away = away
        self.place()

    def listening(self, text):
        self.hearing = text
        self.changed()

    def say(self, text):
        self.notice = text
        self.changed()

    def changed(self):
        if self.shown and self.waiting is None:
            self.waiting = self.root.after(60, self.draw)

    def draw(self):
        self.waiting = None
        if not self.shown:
            return
        chat, last = self.chat, self.chat.messages[-1] if self.chat.messages else None
        answer = "" if self.hearing or self.notice or not last or last.mine else hide_marks(last.text)
        title = self.hearing or self.notice or ("Thinking" if chat.busy and not answer else "Answering" if chat.busy else "Glance" if answer else "What do you need?")
        self.title.configure(text=title, wraplength=self.WIDTH - 220)
        self.dot.itemconfigure(self.light, fill="#FF7A59" if self.hearing else ACCENT)
        self.stop.pack(side="right") if chat.busy else self.stop.pack_forget()
        p = self.page
        p.configure(state="normal")
        p.delete("1.0", "end")
        if answer:
            write_answer(p, answer)
            p.delete("end-1c")
            p.pack(fill="x", pady=(8, 0), before=self.strut)
            self.w.update_idletasks()
            lines = p.count("1.0", "end", "displaylines")
            lines = lines[0] if isinstance(lines, tuple) else lines or 1
            p.configure(height=min(self.MOST, max(1, lines)))
        else:
            p.pack_forget()
        p.configure(state="disabled")
        self.place()

    def place(self):
        if not self.shown or self.away:
            move(self.w, f"+{OFFSCREEN}+{OFFSCREEN}")
            return
        self.w.update_idletasks()
        w, h = self.w.winfo_reqwidth(), self.w.winfo_reqheight()
        x, low = (self.w.winfo_screenwidth() - w) // 2, self.w.winfo_screenheight() - h - 60  # above the taskbar
        blocked = lambda y: any(touch((x - 6, y - 6, w + 12, h + 12), a) for a in self.avoid)
        move(self.w, f"+{x}+{low if blocked(12) and not blocked(low) else 12}")
        self.w.lift()

    def _tick(self):
        """Leaves once you've had time to read, unless it's busy or you're pointing at it."""
        x, y = self.w.winfo_pointerxy()
        over = 0 <= x - self.w.winfo_rootx() < self.w.winfo_width() and 0 <= y - self.w.winfo_rooty() < self.w.winfo_height()
        self.idle = 0.0 if not self.shown or self.chat.busy or self.hearing or over else self.idle + 0.5
        if self.shown and self.idle >= reading_time(self.chat.messages[-1].text if self.chat.messages else ""):
            self.close()
        self.root.after(500, self._tick)


def reading_time(text: str) -> float:
    return min(60.0, 8 + len(text.split()) / 3)


class SettingsWindow:
    def __init__(self, root, settings, on_change, can_see: bool):
        self.s, self.on_change = settings, on_change
        self.w = w = tk.Toplevel(root, class_="Glance", bg=BACK)
        w.title("Glance settings")
        w.resizable(False, False)
        f = ttk.Frame(w, padding=24)
        f.pack()
        self._choice(f, "AI", MODELS, "model")
        self._choice(f, "Help style", STYLES, "help_style")
        if can_see:
            for title, name, keys in (("Shortcut for a window", "window_shortcut", ["Ctrl+Alt+G", "Ctrl+Shift+F9", "F9", "Off"]),
                                      ("Shortcut for an area", "area_shortcut", ["Ctrl+Alt+R", "Ctrl+Shift+F10", "F10", "Off"])):
                now = getattr(settings, name)
                self._choice(f, title, {k: k for k in (keys if now in keys else [now, *keys])}, name)
        row = ttk.Frame(f)
        row.pack(fill="x", pady=(0, 10))
        ttk.Label(row, text="Name it answers to").pack(side="left")
        name = ttk.Entry(row, width=33)
        name.insert(0, settings.name)
        name.pack(side="right")
        name.bind("<KeyRelease>", lambda _: self._set("name", name.get()))
        self._check(f, "Answer right away, without waiting for a question", "answer_right_away")
        self._check(f, "Start a new chat for each new picture", "new_chat_each_time")
        if can_see:
            self._check(f, "Draw on my screen to show things", "point")
            self._check(f, "Show the floating button", "show_button")
            self._check(f, "Use a small bar at the top when I talk", "show_bar")
        self._check(f, "Listen for \u201cHey Glance\u201d. The microphone stays on, and only what you say after it is sent.", "listen")
        ttk.Label(f, text="Anything it should do in every answer").pack(anchor="w", pady=(12, 4))
        extra = text_box(f, 3)
        extra.insert("1.0", settings.extra)
        extra.pack(fill="x")
        extra.bind("<KeyRelease>", lambda _: self._set("extra", extra.get("1.0", "end").strip()))
        ttk.Label(f, text="Questions and pictures go to Claude and count toward your plan's limits.", style="Soft.TLabel").pack(anchor="w", pady=(14, 0))

    def _choice(self, parent, title, options, name):
        row = ttk.Frame(parent)
        row.pack(fill="x", pady=(0, 10))
        ttk.Label(row, text=title).pack(side="left", padx=(0, 24))
        box = ttk.Combobox(row, values=list(options.values()), state="readonly", width=40 if name == "model" else 31)
        box.set(options[getattr(self.s, name)])
        box.pack(side="right")
        box.bind("<<ComboboxSelected>>", lambda _: (self._set(name, list(options)[box.current()]), box.selection_clear()))

    def _check(self, parent, title, name):
        v = tk.BooleanVar(self.w, getattr(self.s, name))
        box = ttk.Checkbutton(parent, text=title, variable=v, command=lambda: self._set(name, v.get()))
        box.variable = v  # Tk forgets it otherwise
        box.pack(anchor="w")

    def _set(self, name, value):
        setattr(self.s, name, value)
        self.on_change()


class FloatingButton:
    """Click for help with the window, hold to talk, drag to move. The lower half picks an area."""
    SIZE, HOLD = 44, 350

    def __init__(self, root, settings, do, on_moved):
        self.root, self.s, self.do, self.on_moved = root, settings, do, on_moved
        n = self.SIZE
        self.w = bare(root, bg=LINE)
        self.c = c = tk.Canvas(self.w, width=n, height=2 * n, bg=BACK, highlightthickness=0, cursor="hand2")
        c.pack(padx=1, pady=1)
        m = n / 2
        star = [(0, -12), (2.6, -2.6), (12, 0), (2.6, 2.6), (0, 12), (-2.6, 2.6), (-12, 0), (-2.6, -2.6)]
        self.star = c.create_polygon([(m + x, m + y) for x, y in star], fill=ACCENT, outline="")
        c.create_line(10, n, n - 10, n, fill=LINE)
        c.create_rectangle(m - 9, n + m - 8, m + 9, n + m + 8, outline=TEXT, dash=(4, 3), width=2)
        self.menu = tk.Menu(self.w, tearoff=False, bg=FIELD, fg=TEXT, activebackground=ACCENT, activeforeground=INK)
        for title, command in (("Open chat", do.open), ("Settings", do.settings), ("Quit Glance", do.quit)):
            self.menu.add_command(label=title, command=command)
        c.bind("<ButtonPress-1>", self._down)
        c.bind("<B1-Motion>", self._move)
        c.bind("<ButtonRelease-1>", self._up)
        c.bind("<ButtonPress-3>", lambda e: self.menu.tk_popup(e.x_root, e.y_root))
        self.start, self.mode, self.timer = (0, 0, 0, 0), None, None
        self.shown = False

    def place(self):
        width, height = self.w.winfo_screenwidth(), self.w.winfo_screenheight()
        x, y = self.s.button_spot or (width - self.SIZE - 18, height // 2 - self.SIZE)
        if not self.s.button_spot or not WINDOWS:  # on Windows, other screens can have any numbers
            x, y = min(max(0, x), width - self.SIZE), min(max(0, y), height - 2 * self.SIZE)
        move(self.w, f"+{x}+{y}")
        self.w.lift()
        self.shown = True

    def hide(self):
        move(self.w, f"+{OFFSCREEN}+{OFFSCREEN}")
        self.shown = False

    def listening(self, on):
        self.c.configure(bg=FIELD if on else BACK)
        self.c.itemconfigure(self.star, fill="#FF7A59" if on else ACCENT)

    def _down(self, e):
        self.start, self.mode = (e.x_root, e.y_root, self.w.winfo_x(), self.w.winfo_y()), "press"
        if e.y < self.SIZE:
            self.timer = self.root.after(self.HOLD, self._held)

    def _held(self):
        self.timer, self.mode = None, "talk"
        self.do.talk(True)

    def _move(self, e):
        dx, dy = e.x_root - self.start[0], e.y_root - self.start[1]
        if self.mode == "press" and abs(dx) + abs(dy) > 6:
            self.mode = "drag"
            self._cancel()
        if self.mode == "drag":
            self.w.geometry(f"+{self.start[2] + dx}+{self.start[3] + dy}")

    def _up(self, e):
        self._cancel()
        mode, self.mode = self.mode, None
        if mode == "talk":
            self.do.talk(False)
        elif mode == "drag":
            self.w.update_idletasks()
            self.s.button_spot = [self.w.winfo_x(), self.w.winfo_y()]
            self.on_moved()
        elif mode == "press":
            self.do.window() if e.y < self.SIZE else self.do.area()

    def _cancel(self):
        if self.timer:
            self.root.after_cancel(self.timer)
            self.timer = None


class AreaPicker:
    """Shows a still picture of the screen to drag a box on. Esc, a right click or a plain click cancels."""

    def __init__(self, root, image, frame, done):
        from PIL import ImageEnhance, ImageTk

        self.done, self.start, self.box, self.image = done, None, None, image
        x, y, width, height = frame
        self.w = w = tk.Toplevel(root, class_="Glance", bg="black", cursor="crosshair")
        w.overrideredirect(True)
        w.attributes("-topmost", True)
        w.geometry(f"{width}x{height}{x:+d}{y:+d}")
        self.bright = image.convert("RGB")
        self.dim = ImageTk.PhotoImage(ImageEnhance.Brightness(self.bright).enhance(0.6), master=root)
        self.clear = None
        self.c = c = tk.Canvas(w, highlightthickness=0, bg="black")
        c.pack(fill="both", expand=True)
        c.create_image(0, 0, image=self.dim, anchor="nw")
        middle = root.winfo_screenwidth() // 2 - x
        self.hint = c.create_text(middle, 110 - y, text="Drag a box around the problem. Esc cancels.", fill="white", font=("TkDefaultFont", 14, "bold"))
        c.create_rectangle(*(v + d for v, d in zip(c.bbox(self.hint), (-18, -11, 18, 11))), fill=BACK, outline=LINE)
        c.tag_raise(self.hint)
        c.bind("<ButtonPress-1>", self._down)
        c.bind("<B1-Motion>", self._move)
        c.bind("<ButtonRelease-1>", self._up)
        c.bind("<ButtonPress-3>", lambda _: self._close(None))
        w.bind("<Escape>", lambda _: self._close(None))
        w.update()
        w.focus_force()

    def _down(self, e):
        self.start = (e.x, e.y)

    def _move(self, e):
        from PIL import ImageTk

        if not self.start:
            return
        (a, b), (c, d) = self.start, (min(max(e.x, 0), self.bright.width), min(max(e.y, 0), self.bright.height))
        self.box = (min(a, c), min(b, d), max(a, c), max(b, d))
        self.c.delete("box")
        if self.box[2] > self.box[0] and self.box[3] > self.box[1]:
            self.clear = ImageTk.PhotoImage(self.bright.crop(self.box), master=self.w)
            self.c.create_image(self.box[0], self.box[1], image=self.clear, anchor="nw", tags="box")
            self.c.create_rectangle(*self.box, outline=ACCENT, width=2, tags="box")

    def _up(self, _):
        b = self.box
        self._close(b if b and b[2] - b[0] >= 12 and b[3] - b[1] >= 12 else None)

    def _close(self, box):
        self.w.destroy()
        self.done(box)


class Highlighter:
    """Draws on top of the screen. Clicks pass through, and it all goes away by itself."""

    def __init__(self, root):
        self.root, self.timer, self.windows, self.covered, self.display = root, None, [], [], None

    def draw(self, marks, screen, seconds, frame) -> bool:
        """frame() gives the picture's place right now, or None once its window is gone. The drawings follow it."""
        self.clear()
        now = frame()
        if not marks or not now:
            return False
        labels = {}
        for m in marks:
            if m.label and m.label not in labels:
                w = bare(self.root, bg="white")
                tk.Label(w, text=m.label, bg=ACCENT, fg=INK, padx=9, pady=3, wraplength=260, justify="left").pack(padx=1, pady=1)
                w.update_idletasks()
                labels[m.label] = w
        placed = place(marks, now, screen, lambda text: (labels[text].winfo_reqwidth(), labels[text].winfo_reqheight()))
        for p in placed:
            if p.kind != "note":
                box, image, mask = picture(p, ACCENT)
                self._show(self._line(image, mask), box[:2])
                self.covered.append(box)
        for p in placed:
            if p.tag and p.label in labels:
                self._show(self._through(labels.pop(p.label)), p.tag[:2])
                self.covered.append(p.tag)
        for w in labels.values():
            w.destroy()
        self._watch(now, frame, time.monotonic() + seconds)
        return True

    def clear(self):
        if self.timer:
            self.root.after_cancel(self.timer)
            self.timer = None
        for w, *_ in self.windows:
            w.destroy()
        self.windows, self.covered = [], []

    def _show(self, w, spot):
        move(w, f"+{spot[0]}+{spot[1]}")
        w.lift()
        self.windows.append((w, *spot))

    def _watch(self, start, frame, end):
        now = frame()
        # A new size moves things around inside the window, so only a move can be followed.
        if time.monotonic() > end or not now or now[2:] != start[2:]:
            self.clear()
            return
        for w, x, y in self.windows:
            if (spot := (x + now[0] - start[0], y + now[1] - start[1])) != (w.winfo_x(), w.winfo_y()):
                move(w, f"+{spot[0]}+{spot[1]}")
        self.timer = self.root.after(200, lambda: self._watch(start, frame, end))

    def _line(self, image, mask):
        """A window that is only as big as the line itself."""
        from PIL import Image, ImageTk

        w = bare(self.root, bg=KEY)
        if WINDOWS:
            image = Image.composite(image, Image.new("RGB", image.size, KEY), mask)
            w.attributes("-transparentcolor", KEY)
        w.photo = ImageTk.PhotoImage(image, master=self.root)  # Tk forgets it otherwise
        tk.Label(w, image=w.photo, bg=KEY, bd=0, highlightthickness=0).pack()
        w.update_idletasks()
        return self._through(w, None if WINDOWS else rows(mask))

    def _through(self, w, shape=None):
        """Lets clicks through a window, and on Linux also cuts it to its shape."""
        w.update_idletasks()
        if WINDOWS:
            w.attributes("-alpha", 0.99)  # only see-through windows can let clicks through
            style(w, 0x00080000 | 0x00000020)
            return w
        from Xlib import X, display
        from Xlib.ext import shape as sh

        if self.display is None:
            self.display = display.Display()
        inside = self.display.create_resource_object("window", w.winfo_id())
        tree = inside.query_tree()
        # Tk puts each window in an invisible outer one, which would still catch the clicks.
        for window in [inside] + ([tree.parent] if tree.parent != tree.root else []):
            if shape is not None:
                window.shape_rectangles(sh.SO.Set, sh.SK.Bounding, X.Unsorted, 0, 0, shape)
            window.shape_rectangles(sh.SO.Set, sh.SK.Input, X.Unsorted, 0, 0, [])
        self.display.sync()
        return w
