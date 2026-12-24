"""Pretends to be the claude program. Saves what it's sent, and points at the red patch in the picture."""
import base64
import io
import json
import os
import sys
import time
from pathlib import Path

out = Path(sys.argv[1])
if sys.argv[2:4] == ["auth", "status"]:
    print('{"loggedIn": true}')
    sys.exit()

from PIL import Image

(out / "environment.txt").write_text("\n".join(os.environ))
(out / "arguments.json").write_text(json.dumps(sys.argv[2:]))


def reply(text):
    for piece in (text[:5], text[5:]):
        event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": piece}}
        print(json.dumps({"type": "stream_event", "event": event}), flush=True)
    print(json.dumps({"type": "result", "subtype": "success", "is_error": False}), flush=True)


for line in sys.stdin.buffer:
    parts = json.loads(line)["message"]["content"]
    number = len(list(out.glob("*.message")))
    answer = "**Done**"
    for p in parts:
        if p["type"] == "image":
            image = Image.open(io.BytesIO(base64.b64decode(p["source"]["data"]))).convert("RGB")
            image.save(out / f"{number}.png")
            red = image.point(lambda v: 255 if v > 200 else 0).split()
            only = Image.eval(red[1], lambda v: 255 - v)
            box = Image.composite(only, Image.new("L", image.size), red[0]).getbbox()
            if box:
                place = [box[0] / image.width, box[1] / image.height, box[2] / image.width, box[3] / image.height]
                answer += "\nDRAW: box, " + ", ".join(f"{v * 1000:.1f}" for v in place) + ", red patch"
                answer += f"\nDRAW: arrow, 900, 920, {place[2] * 1000 + 20:.1f}, {place[3] * 1000 + 30:.1f}, look here"
    text = parts[-1]["text"]
    temp = out / "new"
    temp.write_text(json.dumps({"text": text, "pid": os.getpid()}), encoding="utf-8")
    temp.rename(out / f"{number}.message")
    while "wait forever" in text:
        with open(out / "beat", "a") as f:
            f.write(".")
        time.sleep(0.1)
    reply(answer)
