"""Records into memory only. The microphone is open only while you hold to talk."""
import os
import threading
import wave

import numpy as np

from .speech import RATE


class Recorder:
    def __init__(self):
        self._stream, self._pieces, self._rate = None, [], RATE
        self._heard = threading.Event()

    def start(self, on_listening) -> None:
        self._pieces, self._heard = [], threading.Event()
        if os.environ.get("GLANCE_TEST_WAV"):  # the automated tests have no microphone
            on_listening()
            return
        import sounddevice as sd

        heard, pieces = self._heard, self._pieces

        def receive(data, frames, when, status):
            pieces.append(data[:, 0].copy())
            if not heard.is_set():
                heard.set()
                on_listening()

        try:
            self._rate = RATE
            self._stream = sd.InputStream(samplerate=RATE, channels=1, dtype="float32", callback=receive)
        except sd.PortAudioError:
            # Some microphones only work at their own rate. The speech library converts it.
            self._rate = int(sd.query_devices(kind="input")["default_samplerate"])
            self._stream = sd.InputStream(samplerate=self._rate, channels=1, dtype="float32", callback=receive)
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
