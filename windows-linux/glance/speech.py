"""English speech recognition on this computer. The network is used only to download the model once."""
import os
import threading

# The libraries' own usage reporting is switched off before they load.
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
os.environ["ORT_DISABLE_TELEMETRY"] = "1"

import numpy as np

REPO = "istupakov/parakeet-tdt-0.6b-v2-onnx"
REVISION = "13288b36e8b7a7e90d46f10cae60d9c5ec7b1d45"
FILES = ["config.json", "vocab.txt", "encoder-model.int8.onnx", "decoder_joint-model.int8.onnx"]
RATE = 16000


class SpeechEngine:
    def __init__(self):
        self._model, self._one = None, threading.RLock()  # one thing at a time

    def load(self, status=lambda text: None):
        with self._one:
            self._load(status)

    def _load(self, status):
        if self._model is not None:
            return
        import onnx_asr
        import onnxruntime
        from huggingface_hub import snapshot_download
        from huggingface_hub.errors import LocalEntryNotFoundError

        onnxruntime.disable_telemetry_events()
        wanted = {"repo_id": REPO, "revision": REVISION, "allow_patterns": FILES}
        try:
            path = snapshot_download(**wanted, local_files_only=True)
            if not all(os.path.exists(os.path.join(path, f)) for f in FILES):
                raise LocalEntryNotFoundError("incomplete")
        except LocalEntryNotFoundError:
            status("Downloading the speech model (about 650 MB, once)")
            path = snapshot_download(**wanted)
        status("Loading the speech model")
        self._model = onnx_asr.load_model("nemo-parakeet-tdt-0.6b-v2", path=path, quantization="int8",
                                          providers=["CPUExecutionProvider"])

    def transcribe(self, samples: np.ndarray, rate: int = RATE) -> str:
        if len(samples) < 0.3 * rate:
            return ""
        with self._one:
            self.load()
            parts = [self._model.recognize(p, sample_rate=rate).strip() for p in split(samples, rate)]
        return " ".join(p for p in parts if p)


def split(samples: np.ndarray, rate: int, longest: float = 60, earliest: float = 40) -> list[np.ndarray]:
    """Cuts long recordings at their quietest moments, because the model slows down and uses a lot of memory on long ones."""
    parts, step = [], int(rate * 0.05)
    while len(samples) > longest * rate:
        window = samples[int(earliest * rate): int(longest * rate)]
        frames = window[: len(window) // step * step].reshape(-1, step)
        energy = np.convolve((frames ** 2).mean(axis=1), np.ones(6) / 6, mode="valid")  # 0.3 seconds
        cut = int(earliest * rate) + (int(energy.argmin()) + 3) * step
        parts.append(samples[:cut])
        samples = samples[cut:]
    return parts + [samples]
