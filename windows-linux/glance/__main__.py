"""Starts Glance and connects its parts."""
import os
import queue
import sys
import threading
import time
import tkinter as tk
import traceback
from concurrent.futures import ThreadPoolExecutor

from . import claude
from . import settings as st
from . import system as sy
from .audio import Recorder
from .chat import Chat
from .ears import OpenMic, is_clear, is_stop, wake_words
from .settings import log
from .speech import SpeechEngine
from .text import strip_name
from .windows import OFFSCREEN, WINDOWS, AreaPicker, Bar, ChatWindow, FloatingButton, Highlighter, SettingsWindow, prepare

LONGEST_TALK = 60


class Glance:
    def __init__(self, system):
        self.system, self.settings = system, st.load()
        self.events: queue.SimpleQueue = queue.SimpleQueue()  # other threads only ever put things in here
        self.last_window, self.looking, self.talking, self.saving = None, False, None, None
        self.shortcuts = None
        self.recorder, self.speech = Recorder(), SpeechEngine()
        self.waking, self.ears_on, self.ears_ready, self.locked, self.was_open = False, False, False, False, False
        self.ears = OpenMic(self.speech.transcribe, lambda: self.settings.name, lambda: self.events.put((self.woken, ())),
                            lambda words: self.events.put((self.told, (words,))), lambda e: log(f"listening failed: {type(e).__name__}"))
        # One thread each, so recording steps stay in order and the speech model does one thing at a time.
        self.audio, self.work = ThreadPoolExecutor(1), ThreadPoolExecutor(1)

        self.root = tk.Tk(className="Glance")
        self.root.report_callback_exception = log_error
        prepare(self.root)
        buttons = Buttons(self)
        self.chat = Chat(self.settings, self.make_session, self.changed, self.draw, system.can_see)
        self.window_ui = ChatWindow(self.root, self.chat, buttons, system.can_see)
        self.settings_ui = None
        self.bar = Bar(self.root, self.chat, buttons) if system.can_see else None
        self.box = Highlighter(self.root) if system.can_see else None
        self.button = FloatingButton(self.root, self.settings, buttons, self.save_soon) if system.can_see else None
        self.root.protocol("WM_DELETE_WINDOW", self.close)
        self.apply()

    def run(self):
        threading.Thread(target=lambda: self.events.put((self.checked, (claude.problem(),))), daemon=True).start()
        self.window_ui.changed()
        self.poll()
        self.watch()
        threading.Thread(target=self.watch_lock, daemon=True).start()
        self.root.mainloop()

    def poll(self):
        try:
            while True:
                function, values = self.events.get_nowait()
                function(*values)
        except queue.Empty:
            pass
        self.root.after(15, self.poll)

    def watch(self):
        """Remembers which window you were in, because clicking Glance can bring its own to the front."""
        if window := self.system.front_window():
            if window != self.last_window and self.box:
                self.box.clear()
            self.last_window = window
        self.root.after(200, self.watch)

    def watch_lock(self):
        """Runs on its own thread, because asking Linux takes a moment."""
        while True:
            locked = self.settings.listen and self.system.locked()
            if locked != self.locked:
                self.events.put((self.lock_changed, (locked,)))
            if self.ears.silent():
                self.audio.submit(self.open_ears)
            time.sleep(3)

    def lock_changed(self, locked):
        self.locked = locked
        self.listen_or_not()

    def checked(self, problem):
        log("claude: " + ("needs setup" if problem else "ready"))
        if problem:
            self.window_ui.say(problem)

    def make_session(self, model, system, on_event):
        return claude.ClaudeSession(model, system, lambda e: self.events.put((on_event, (e,))))

    def changed(self):
        if self.chat.busy and self.box and self.box.windows:
            self.box.clear()
            self.bar.avoid = []
        self.window_ui.changed()
        if self.bar:
            self.bar.changed()

    def say(self, text):
        self.window_ui.say(text)
        if self.bar:
            self.bar.say(text)

    # Talking uses the bar, unless the chat is already open.

    def is_open(self):
        return self.root.state() == "normal" or bool(self.bar and self.bar.shown)

    def present(self):
        if self.bar and self.settings.show_bar and self.root.state() != "normal":
            self.bar.show()
        else:
            self.open(typing=False)

    # Settings and windows

    def apply(self):
        if self.button:
            if self.settings.show_button and not self.button.shown:
                self.button.place()
            elif not self.settings.show_button and self.button.shown:
                self.button.hide()
                self.open()  # otherwise there would be no way back
        self.listen_or_not()
        wanted = {"window": self.settings.window_shortcut, "area": self.settings.area_shortcut}
        if wanted != self.shortcuts:
            self.shortcuts = wanted
            taken = self.system.set_shortcuts(wanted, lambda name: self.events.put((getattr(self, name), ())))
            log(f"shortcuts ready, {len(taken)} taken")
            if taken:
                self.window_ui.say(f"Another app already uses {' and '.join(taken)}. You can pick a different shortcut in Settings.")

    def save_soon(self):
        if self.saving:
            self.root.after_cancel(self.saving)
        self.saving = self.root.after(400, self.save)

    def save(self):
        self.saving = None
        try:
            st.save(self.settings)
        except OSError as e:
            self.window_ui.say(f"Couldn't save the settings: {e.strerror}")
        self.apply()

    def open(self, typing=True):
        if self.bar:
            self.bar.close()
        self.root.deiconify()
        self.root.lift()
        if typing:
            self.root.focus_force()
            self.window_ui.entry.focus_set()

    def close(self):
        if self.button and self.button.shown:
            self.box.clear()
            self.root.withdraw()
        else:
            self.quit()

    def quit(self):
        self.chat.reset()
        if self.saving:
            self.save()
        self.root.destroy()
        os._exit(0)  # a download or a recording may still be running

    def open_settings(self):
        if self.settings_ui and self.settings_ui.w.winfo_exists():
            self.settings_ui.w.lift()
            self.settings_ui.w.focus_force()
        else:
            self.settings_ui = SettingsWindow(self.root, self.settings, self.save_soon, self.system.can_see)

    # Looking

    def window(self):
        self.look(area=False)

    def area(self):
        self.look(area=True)

    def look(self, area, words=None, fresh=True):
        """Moves Glance out of the way, takes the picture and comes back. With words, they are the question."""
        if self.looking or not self.system.can_see:
            return
        self.looking = True
        self.box.clear()
        target, visible, place = self.last_window, self.root.state() == "normal", self.root.geometry()
        self.button.hide()
        self.bar.step_aside(True)
        if visible and WINDOWS:
            self.root.geometry(f"+{OFFSCREEN}+{OFFSCREEN}")  # hiding it would fade out slowly and end up in the picture
        elif visible:
            self.root.withdraw()

        def back():
            if visible and WINDOWS:
                self.root.geometry(place)
            elif visible:
                self.root.geometry(place)
                self.root.deiconify()
            if self.settings.show_button:
                self.button.place()
            self.bar.step_aside(False)

        def take():
            shot = problem = None
            try:
                frame = self.system.screen() if area else target and self.system.frame(target)
                if not frame:
                    problem = "There's no open window to look at. Click the one you want, then try again."
                else:
                    image = self.system.grab()
                    left, top = self.system.screen()[:2]
                    if area:
                        AreaPicker(self.root, image, frame, lambda box: picked(image, left, top, box))
                        return
                    x, y, w, h = frame
                    image = image.crop((x - left, y - top, x - left + w, y - top + h))
                    shot = sy.Shot(image, sy.encode(image), frame, target)
            except Exception as e:
                log(f"picture failed: {type(e).__name__}: {e}")
                problem = "The screen picture didn't work. Try again."
            finish(shot, problem)

        def picked(image, left, top, box):
            shot = None
            if box:
                image = image.crop(box)
                shot = sy.Shot(image, sy.encode(image), (box[0] + left, box[1] + top, image.width, image.height))
            finish(shot, None)

        def finish(shot, problem):
            self.looking = False
            back()
            if words is not None:
                self.chat.heard(words, shot, fresh)
            elif shot:
                self.window_ui.notice = ""
                self.chat.received(shot)
            elif problem:
                self.window_ui.say(problem)
            else:
                return
            self.open() if words is None else self.present()

        self.root.after(200, take)

    def copied(self):
        try:
            image = self.system.copied_picture()
            shot = sy.Shot(image, sy.encode(image))
        except Exception as e:
            self.window_ui.say(str(e) if type(e) is OSError else "That picture couldn't be read. Try copying it again.")
            return
        self.window_ui.notice = ""
        self.chat.received(shot)

    def draw(self, shot, marks):
        # Windows move, so keep asking where this one is. After a change of size, things aren't where they were.
        frame = lambda: self.system.frame(shot.window) if shot.window else shot.frame
        now = frame()
        if self.box and now and shot.frame and now[2:] == shot.frame[2:]:
            self.box.draw(marks, self.system.screen(), 12 + 5 * len(marks), frame)
            self.bar.avoid = list(self.box.covered)
            self.bar.changed()

    # Talking

    def talk(self, on):
        if on and self.talking is None:
            mine = self.talking = object()
            self.was_open = self.is_open()
            self.waking = False
            self.listen_or_not()
            self.show_listening("Listening")
            self.present()

            def start():
                try:
                    self.recorder.start(lambda: None)
                except Exception as e:
                    log(f"microphone failed: {type(e).__name__}: {e}")
                    self.events.put((self.no_microphone, (mine,)))

            self.audio.submit(start)
            self.root.after(LONGEST_TALK * 1000, lambda: self.talk(False) if self.talking is mine else None)
        elif not on and self.talking is not None:
            self.talking = None
            self.show_listening(None)
            self.work.submit(self.understand, self.audio.submit(self.recorder.stop), not self.was_open)
            self.listen_or_not()

    def show_listening(self, text):
        self.window_ui.talk.configure(text=text or "Hold to talk")
        if self.button:
            self.button.listening(bool(text))
        if self.bar:
            self.bar.listening(text)

    # Hey Glance

    def listen_or_not(self):
        """Opens or closes the microphone for "Hey Glance". It is closed while you hold to talk, so the two never fight over it."""
        want = self.settings.listen and not self.locked and self.talking is None
        if want and not self.ears_ready:
            if self.ears_ready is False:
                self.ears_ready = None  # loading
                self.work.submit(self.load_ears)
            return
        if want == self.ears_on:
            return
        self.ears_on = want
        if not want and self.waking:
            self.waking = False
            self.show_listening(None)
        self.audio.submit(self.open_ears if want else self.ears.close)

    def load_ears(self):
        """Runs on the speech thread, because the first time it downloads the speech model."""
        try:
            self.speech.load(lambda text: self.events.put((self.say, (text,))))
        except Exception as e:
            log(f"speech failed: {type(e).__name__}")
            self.events.put((self.ears_loaded, (False,)))
            return
        self.events.put((self.ears_loaded, (True,)))

    def ears_loaded(self, ok):
        if ok:
            self.ears_ready = True
            self.window_ui.say("")
            self.listen_or_not()
        else:
            self.say("I couldn't get the speech model, so I'm not listening for \u201cHey Glance\u201d. Check your internet, then start Glance again.")

    def open_ears(self):
        """Runs on the recording thread."""
        try:
            self.ears.open()
            log("listening")
        except Exception as e:
            log(f"microphone failed: {type(e).__name__}")
            self.events.put((self.say, ("The microphone didn't open, so I'm not listening for \u201cHey Glance\u201d. Check that it's connected and allowed.",)))

    def woken(self):
        if not self.ears_on:
            return
        self.was_open, self.waking = self.is_open(), True
        self.clear_notice()
        self.show_listening("Listening")
        self.present()

    def told(self, words):
        if not self.waking:
            return
        self.waking = False
        self.show_listening(None)
        if self.box and self.box.windows and is_clear(words):
            self.box.clear()
            if not self.was_open:
                self.bar.close()
            return
        if is_stop(words) or not words:
            if words and self.chat.busy:
                self.chat.stop()
            elif self.bar and not self.chat.busy and (words or not self.was_open):
                self.bar.close()
            return
        self.heard(words, not self.was_open)

    def clear_notice(self):
        self.window_ui.notice = ""
        if self.bar:
            self.bar.notice = ""

    def no_microphone(self, mine):
        if self.talking is mine:
            self.talking = None
            self.show_listening(None)
        self.say("The microphone didn't open. Check that it's connected and allowed.")
        self.listen_or_not()
        self.present()

    def understand(self, recording, fresh):
        """Runs on the speech thread."""
        try:
            samples, rate = recording.result()
            self.speech.load(lambda text: self.events.put((self.say, (text,))))
            text = self.speech.transcribe(samples, rate)
            words = wake_words(text, self.settings.name)
            words = strip_name(text, self.settings.name) if words is None else words
        except Exception as e:
            log(f"speech failed: {type(e).__name__}")
            self.events.put((self.say, ("I couldn't turn that into words. The first time, it needs the internet to download the speech model.",)))
            return
        self.events.put((self.heard, (words, fresh)))

    def heard(self, words, fresh):
        if not words:
            self.say("I didn't hear anything. Hold, speak, then let go.")
            self.present()
            return
        self.clear_notice()
        if self.system.can_see and self.last_window and not self.looking:
            self.look(area=False, words=words, fresh=fresh)
        else:
            self.chat.heard(words, None, fresh)
            self.present()


def log_error(kind, error, trace, *_):
    """Only the kind of error and where it was, because its words could hold something private."""
    where = [f"{os.path.basename(f.filename)}:{f.lineno}" for f in traceback.extract_tb(trace)][-3:]
    log(f"error: {kind.__name__} at {' > '.join(where)}")


class Buttons:
    """What the windows' buttons may start."""

    def __init__(self, app):
        self.window, self.area, self.copied, self.talk = app.window, app.area, app.copied, app.talk
        self.open, self.settings, self.quit = app.open, app.open_settings, app.quit


def main():
    if sys.stderr is None:  # Windows gives apps without a console nowhere to print, which breaks the download's progress bar
        sys.stdout = sys.stderr = open(os.devnull, "w")
    if WINDOWS:
        import ctypes

        ctypes.WinDLL("shcore").SetProcessDpiAwareness(2)  # real pixels on every screen, so pictures and boxes line up
    threading.excepthook = lambda a: log_error(a.exc_type, a.exc_value, a.exc_traceback)
    system = sy.current()
    if not system.only_copy():
        sys.exit("Glance is already running.")
    Glance(system).run()


if __name__ == "__main__":
    main()
