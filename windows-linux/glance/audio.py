"""Records into memory only, while you hold to talk. Listening for "Hey Glance" is in ears.py."""
import os
import threading
import wave

import numpy as np

from .speech import RATE


def open_stream(receive):
    """The microphone, not started yet, and its rate. receive(samples) is called from another thread."""
    import sounddevice as sd

    def pass_on(data, frames, when, status):
        receive(data[:, 0].copy())

    try:
        return sd.InputStream(samplerate=RATE, channels=1, dtype="float32", callback=pass_on), RATE
    except sd.PortAudioError:
        # Some microphones only work at their own rate. The speech library converts it.
        rate = int(sd.query_devices(kind="input")["default_samplerate"])
        return sd.InputStream(samplerate=rate, channels=1, dtype="float32", callback=pass_on), rate


class Recorder:
    def __init__(self):
        self._stream, self._pieces, self._rate = None, [], RATE
        self._heard = threading.Event()

    def start(self, on_listening) -> None:
        self._pieces, self._heard = [], threading.Event()
        if os.environ.get("GLANCE_TEST_WAV"):  # the automated tests have no microphone
            on_listening()
            return
        heard, pieces = self._heard, self._pieces

        def receive(piece):
            pieces.append(piece)
            if not heard.is_set():
                heard.set()
                on_listening()

        self._stream, self._rate = open_stream(receive)
        self._stream.start()

    def stop(self) -> tuple[np.ndarray, int]:
        if path := os.environ.get("GLANCE_TEST_WAV"):
            return read_wav(path)
        stream, self._stream = self._stream, None
        if stream is not None:
            stream.stop()  # waits for the last piece
            stream.close()
        pieces, self._pieces = self._pieces, []
        return (np.concatenate(pieces) if pieces else np.zeros(0, np.float32)), self._rate


def read_wav(path: str) -> tuple[np.ndarray, int]:
    with wave.open(path, "rb") as w:
        if w.getsampwidth() != 2:
            raise ValueError("Only 16-bit WAV files work here.")
        data = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").reshape(-1, w.getnchannels())
        return data[:, 0].astype(np.float32) / 32768, w.getframerate()
