"""Finds "Hey Glance" in the sound from an open microphone. Speech becomes text on this computer, and sound is only kept in memory, for a few seconds."""
import os
import queue
import re
import threading
import time

import numpy as np

from .audio import open_stream, read_wav
from .speech import RATE

# "Glance", and ways the speech model writes it when it is said quickly, such as "glans" and "glounce". Not "Glen", which is a real name.
SOUNDS_LIKE = "gl(?:a|o|ou|au)n(?:ce|ces|s|se|ds|ts|tz|z)"
STOPS = {"stop", "stop it", "stop that", "cancel", "cancel that", "never mind", "nevermind"}


CLEARS = {"clear", "clear it", "clear that", "clear this", "clear the screen", "clear the drawings", "clear the drawing", "hide that", "hide it", "hide the drawings",
          "erase that", "erase it"}


def find_wake(text: str, name: str) -> re.Match | None:
    names = SOUNDS_LIKE + (f"|{re.escape(name.strip())}" if name.strip() else "")
    # Some accents come out as "He glanced," so that counts too, but only as the first words and with the pause after it.
    return re.search(rf"(?:\b(?:hey|hay|hi|okay|ok|k)\b[,.!]?\s+(?:{names})\b|^\s*he glanced(?=[,.]))[\s,.!?:;-]*", text, re.IGNORECASE)


def wake_words(text: str, name: str) -> str | None:
    """What was said after "Hey Glance", or None if nobody said it. "Hey" and the chosen name work too."""
    m = find_wake(text, name)
    return text[m.end():].strip() if m else None


def is_stop(words: str) -> bool:
    return words.lower().strip(" \t\n.,!?;:") in STOPS


def is_clear(words: str) -> bool:
    """Asks to take the drawings away."""
    return words.lower().strip(" \t\n.,!?;:") in CLEARS


class Ears:
    """Give it sound with hear(). It calls on_wake() when it hears its name, then on_words(words), with "" if nothing followed."""

    def __init__(self, transcribe, name, on_wake, on_words, rate=RATE, behind=lambda: False):
        """behind() says whether sound is piling up. Then it skips the checks it can do without."""
        self.transcribe, self.name, self.on_wake, self.on_words, self.rate, self.behind = transcribe, name, on_wake, on_words, rate, behind
        self.frame = int(rate * 0.03)
        self.rest, self.clip, self.levels = np.zeros(0, np.float32), [], []
        self.loud, self.still, self.since_check, self.since_wake, self.before = 0, 0.0, 0.0, 0.0, 2
        self.talking = self.fresh = self.awake = False

    def hear(self, sound: np.ndarray) -> None:
        self.rest = np.concatenate([self.rest, sound])
        whole = len(self.rest) // self.frame * self.frame
        pieces, self.rest = self.rest[:whole].reshape(-1, self.frame), self.rest[whole:]
        for piece in pieces:
            self._take(piece)

    def _seconds(self) -> float:
        return len(self.clip) * self.frame / self.rate

    def _keep(self, seconds: float) -> None:
        self.clip = self.clip[-int(seconds * self.rate / self.frame):]

    def _text(self) -> str:
        return self.transcribe(np.concatenate(self.clip), self.rate)

    def _take(self, piece: np.ndarray) -> None:
        level = float(np.sqrt(np.mean(piece ** 2)))
        # Even while someone talks, the quietest moments show how loud the room itself is.
        room = sorted(self.levels)[len(self.levels) // 10] if self.levels else 0.0
        is_loud = level > max(0.004, room * 2.2)
        self.levels = [*self.levels[-99:], level]
        seconds = self.frame / self.rate
        self.clip.append(piece)
        self.loud = self.loud + 1 if is_loud else 0
        self.still = 0.0 if is_loud else self.still + seconds
        if self.loud >= 3:
            self.talking = self.fresh = True

        if self.awake:
            self.since_wake += seconds
            long = self._seconds() > 30
            if long or self.fresh and self.still >= 1.1:
                self.fresh = False
                text = self._text()
                words = wake_words(text, self.name())
                if words is None:  # it heard its name before, even if this time the name was spelled some other way
                    words = " ".join(text.split()[self.before:])
                if words or long:
                    self._end(words)
                    return
            if not self.fresh and self.still >= 1.1 and self.since_wake > 7:
                self._end("")
            return
        if not self.talking:
            self._keep(0.5)
            return
        self.since_check += seconds
        over = self.still >= 0.6
        if not over and (self.since_check < 1.5 or self.behind()):
            if self._seconds() > 8:
                self._keep(5)
            return
        self.since_check = 0.0
        text = self._text()
        if m := find_wake(text, self.name()):
            self.before = len(text[:m.end()].split())
            self.awake, self.since_wake, self.fresh = True, 0.0, bool(text[m.end():]) or not over
            self.on_wake()
        elif over:
            self.talking = self.fresh = False
            self._keep(0.5)
        elif self._seconds() > 5:
            self._keep(2)

    def _end(self, words: str) -> None:
        self.awake = self.talking = self.fresh = False
        self.still, self.clip = 0.0, []
        self.on_words(words)


class OpenMic:
    """Keeps the microphone on and gives the sound to Ears on a thread of its own. Call open and close from one thread."""

    def __init__(self, transcribe, name, on_wake, on_words, on_error):
        self.transcribe, self.name, self.on_wake, self.on_words, self.on_error = transcribe, name, on_wake, on_words, on_error
        self.sound: queue.SimpleQueue = queue.SimpleQueue()
        self.stream, self.turn, self.last_sound = None, 0, 0.0
        threading.Thread(target=self._work, daemon=True).start()

    def open(self) -> None:
        self.close()
        turn, self.last_sound = self.turn, time.monotonic()

        def receive(piece):
            self.last_sound = time.monotonic()
            self.sound.put((turn, rate, piece))

        if path := os.environ.get("GLANCE_TEST_MIC"):  # the automated tests have no microphone
            rate, self.stream = RATE, PretendMic(path, receive)
        else:
            rate = RATE
            self.stream, rate = open_stream(receive)
            self.stream.start()

    def close(self) -> None:
        self.turn += 1  # sound that is still waiting is thrown away
        stream, self.stream = self.stream, None
        if stream is not None:
            stream.stop()
            stream.close()

    def silent(self) -> bool:
        """The microphone was unplugged, or the computer slept."""
        return self.stream is not None and time.monotonic() - self.last_sound > 5

    def _work(self):
        ears, current = None, None
        while True:
            turn, rate, piece = self.sound.get()
            if turn != self.turn:
                ears = None
                continue
            if ears is None or turn != current:
                current = turn
                only = lambda f, mine=turn: lambda *a: f(*a) if mine == self.turn else None
                ears = Ears(self.transcribe, self.name, only(self.on_wake), only(self.on_words), rate, lambda: self.sound.qsize() > 30)
            try:
                ears.hear(piece)
            except Exception as e:
                ears = None
                self.on_error(e)


class PretendMic:
    """For the tests: silence, and the sound of a WAV file whenever one appears at the path."""

    def __init__(self, path, receive):
        self.path, self.receive, self.on = path, receive, True
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        step, left, noise = RATE // 10, np.zeros(0, np.float32), np.random.default_rng(1)
        while self.on:
            if not len(left) and os.path.exists(self.path):
                left, rate = read_wav(self.path)
                os.remove(self.path)
                left = np.interp(np.arange(0, len(left), rate / RATE), np.arange(len(left)), left).astype(np.float32)
            piece, left = left[:step], left[step:]
            piece = np.pad(piece, (0, step - len(piece))) + noise.uniform(-0.001, 0.001, step).astype(np.float32)
            self.receive(piece.astype(np.float32))
            time.sleep(0.1)

    def stop(self):
        self.on = False

    def close(self):
        pass
