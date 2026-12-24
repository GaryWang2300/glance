"""Checks that need no screen, microphone or Claude. The cases follow SelfTest.swift in the Mac app."""
import json
import os
import sys
from types import SimpleNamespace

import numpy as np
import pytest

from glance import claude
from glance import settings as st
from glance.chat import Chat, system_prompt
from glance.drawing import Mark, find_marks, picture, place, rows, touch
from glance.ears import Ears, is_clear, is_stop, wake_words
from glance.text import blocks, hide_marks, inline, strip_name


# Settings

def test_settings_round_trip(tmp_path):
    path = tmp_path / "new" / "settings.json"
    s = st.Settings(button_spot=[10, 20], extra="Zoë")
    st.save(s, path)
    assert st.load(path) == s
    if sys.platform != "win32":
        assert os.stat(path).st_mode & 0o777 == 0o600


def test_settings_keep_good_values():
    s, problems = st.decode({"help_style": "hints", "model": "gone", "point": 1, "new": 1, "button_spot": ["x", 2]})
    assert (s.help_style, s.model, s.point, s.button_spot) == ("hints", "sonnet", True, [])
    assert sorted(problems) == ["button_spot", "model", "point"]


def test_broken_settings_are_backed_up(tmp_path):
    (tmp_path / "settings.json").write_text("broken")
    assert st.load(tmp_path / "settings.json") == st.Settings()
    assert [p.read_text() for p in tmp_path.glob("settings.backup-*")] == ["broken"]


@pytest.mark.parametrize("text,want", [
    ("Ctrl+Alt+G", ({"ctrl", "alt"}, "g")), ("F9", (set(), "f9")), ("ctrl + shift + F10", ({"ctrl", "shift"}, "f10")),
    ("G", None), ("Shift+G", None), ("Off", None), ("", None), ("Hyper+G", None), ("F13", None)])
def test_shortcuts(text, want):
    assert st.parse_shortcut(text) == want


# Claude's replies

@pytest.mark.parametrize("line,want", [
    ('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hi"}}}', ("text", "hi")),
    ('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}}', None),
    ('{"type":"result","subtype":"success","is_error":false,"result":"hi"}', ("done", None)),
    ('{"type":"result","subtype":"success","is_error":true,"result":"You\'ve hit your limit"}', ("failed", "You've hit your limit")),
    ("not json", None), ("[]", None)])
def test_parse(line, want):
    assert claude.parse(line.encode()) == want


def test_sign_in_help_and_environment(monkeypatch):
    assert claude.explain("Not logged in · Please run /login").startswith("Claude isn't signed in")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "x")
    monkeypatch.setenv("ANTHROPIC_AUTH_TOKEN", "x")
    assert not [k for k in claude.environment() if "ANTHROPIC" in k.upper()]


def test_message():
    d = json.loads(claude.message("hi", (b"abc", "image/png")))
    assert d["message"]["content"][0]["source"] == {"type": "base64", "media_type": "image/png", "data": "YWJj"}


# Answers

def test_blocks():
    assert blocks("# T\n\n**x = 6**\n1. a\n  - b\n```swift\nlet a\n```\nend") == [
        ("heading", "T"), ("text", "**x = 6**"), ("item", "1.", "a", 0), ("item", "•", "b", 1), ("code", "let a"), ("text", "end")]
    assert blocks("```\na") == [("code", "a")]


def test_inline():
    assert inline("a **b** `c*d*` *e* [tap](https://example.com) 2 * 3 * 4") == [
        ("a ", ""), ("b", "bold"), (" ", ""), ("c*d*", "code"), (" ", ""), ("e", "italic"), (" ", ""), ("tap", ""), (" 2 * 3 * 4", "")]


def test_marks():
    assert find_marks('Press it.\nDRAW: circle, 100, 200, 300, 400, Save, then close\nDRAW: arrow, 10, 20, 500, 600\nDRAW: note, 700, 50, "Start here"\nPOINT: 0, 0, 500, 250') == [
        Mark("circle", (0.1, 0.2), (0.3, 0.4), "Save, then close"), Mark("arrow", (0.01, 0.02), (0.5, 0.6)),
        Mark("note", (0.7, 0.05), (0.7, 0.05), "Start here"), Mark("box", (0, 0), (0.5, 0.25))]
    assert find_marks("DRAW: circle, 300, 200, 100, 400, x\nDRAW: arrow, 5, 5, 5, 5\nDRAW: note, 5, 5\nDRAW: star, 1, 2, 3, 4\nDRAW: box, 1, 2, 3000, 4\nDRAW: box, 1, 2") == []
    assert len(find_marks("DRAW: box, 1, 2, 3, 4\n" * 20)) == 6
    for text in ("Press it.\nDRAW: box, 1, 2, 3, 4, x", "Press it.\nDR", "Press it.\nPOI", 'Press it.\nDO: {"action":"look"}'):
        assert hide_marks(text) == "Press it."


def test_places():
    page, screen, measure = (100, 100, 400, 400), (0, 0, 1000, 800), lambda text: (len(text) * 10, 26)
    box = place([Mark("box", (0, 0), (0.5, 0.25), "Save")], page, screen, measure)[0]
    assert box.shape == (95, 95, 210, 110) and box.tag == (95, 63, 40, 26)
    crowd = place([Mark("box", (0, i * 0.2), (0.3, i * 0.2 + 0.1), f"Step {i}") for i in range(4)], page, screen, measure)
    assert not any(touch(a.tag, b.shape) or a is not b and touch(a.tag, b.tag) for a in crowd for b in crowd)
    x, y, w, h = place([Mark("note", (1, 1), (1, 1), "At the corner")], screen, screen, measure)[0].tag
    assert x + w <= 1000 and y + h <= 800


@pytest.mark.parametrize("kind", ["box", "circle", "arrow"])
def test_pictures(kind):
    p = place([Mark(kind, (0.2, 0.2), (0.6, 0.5))], (100, 100, 400, 400), (0, 0, 1000, 800), None)[0]
    (x, y, w, h), image, mask = picture(p, "#6C8CFF")
    assert image.size == mask.size == (w, h)
    dots = np.asarray(mask) > 0
    assert sum(a * b for _, _, a, b in rows(mask)) == dots.sum() > 100
    spot = {"box": (p.tail[0] - 5, 240), "circle": (p.shape[0], p.shape[1] + p.shape[3] // 2) if p.shape else None, "arrow": p.tail}[kind]
    assert image.getpixel((spot[0] - x, spot[1] - y)) == (0x6C, 0x8C, 0xFF) and dots[spot[1] - y, spot[0] - x]
    if kind != "arrow":
        assert not dots[h // 2, w // 2]  # you can see through the middle


@pytest.mark.parametrize("said,want", [
    ("Hey Athena, open Notes.", "open Notes."), ("Hey, Athena. What's this?", "What's this?"), ("athena close it", "close it"),
    ("Who was Athena?", "Who was Athena?"), ("Athenaeum hours", "Athenaeum hours")])
def test_name(said, want):
    assert strip_name(said, "Athena") == want


# Hey Glance

@pytest.mark.parametrize("said,want", [
    ("Hey Glance, open Notes.", "open Notes."), ("Hey glans what's this?", "what's this?"), ("Okay, Athena. Help me", "Help me"), ("Hey Glance.", ""),
    ("Hey glounce, stop", "stop"), ("He glanced, what is this?", "what is this?"), ("So anyway. Hey Glance, help", "help"),
    ("He glanced at it", None), ("At a glance it's fine", None), ("Glance at this", None), ("Hey, take a glance", None), ("They glance", None), ("Hey Glen, hi", None)])
def test_wake(said, want):
    assert wake_words(said, "Athena") == want


def test_stop():
    assert is_stop("Stop.") and is_stop("Never mind") and not is_stop("stop the music")
    assert is_clear("Clear that.") and not is_clear("clear the first field")


def listen(parts, texts, behind=False):
    """Plays (loud, seconds) parts to the ears. Each check of the sound gets the next text."""
    log, texts = [], iter(texts)

    def transcribe(samples, rate):
        log.append("check")
        return next(texts)

    ears = Ears(transcribe, lambda: "Athena", lambda: log.append("wake"), lambda w: log.append(("words", w)), behind=lambda: behind)
    noise = np.random.default_rng(1)
    for loud, seconds in parts:
        sound = noise.uniform(-0.001, 0.001, int(seconds * 16000)) + (0.2 * np.sin(np.arange(int(seconds * 16000)) * 0.1) if loud else 0)
        for i in range(0, len(sound), 1600):
            ears.hear(sound[i:i + 1600].astype(np.float32))
    return log


def test_ears():
    assert listen([(0, 5)], []) == []  # silence costs nothing
    assert listen([(0, 1), (1, 0.7), (0, 2)], ["Nice weather."]) == ["check"]
    assert listen([(0, 1), (1, 1.2), (0, 2)], ["Hey Glance, help", "Hey Glance, help me."]) == ["check", "wake", "check", ("words", "help me.")]
    # The name first, then a pause, then the question
    assert listen([(0, 1), (1, 0.6), (0, 2.5), (1, 1), (0, 2)], ["Hey Glance.", "Hey Glance. What is this?"]) == ["check", "wake", "check", ("words", "What is this?")]
    # The name spelled another way the second time
    assert listen([(0, 1), (1, 1.2), (0, 2)], ["Hey Glance, help", "Hey Glen, help me."])[-1] == ("words", "help me.")
    assert listen([(0, 1), (1, 0.6), (0, 9)], ["Hey Glance."]) == ["check", "wake", ("words", "")]
    # A slow computer checks only at pauses
    assert listen([(0, 1), (1, 1.2), (1, 3), (0, 2)], ["Long talk."], behind=True) == ["check"]


def test_microphone_starts_off():
    assert st.Settings().listen is False


# The conversation, with a pretend Claude

class Fake:
    def __init__(self, on_event):
        self.event, self.sent, self.stopped = on_event, [], False

    def send(self, text, picture):
        self.sent.append((text, picture is not None))

    def stop(self):
        self.stopped = True


def test_conversation():
    made, points, s = [], [], st.Settings()
    shot = SimpleNamespace(picture=(b"x", "image/png"))

    def make(model, system, on_event):
        made.append(Fake(on_event))
        return made[-1]

    chat = Chat(s, make, on_draw=lambda *a: points.append(a))
    chat.received(shot)
    assert made[0].sent[0][1]
    made[0].event(("text", "x = "))
    made[0].event(("text", "6\nPOINT: 1, 2, 3, 4, here"))
    made[0].event(("done", None))
    assert chat.messages[-1].text.startswith("x = 6") and len(points) == 1 and not chat.busy
    chat.submit("why?")
    assert len(made) == 1  # a follow-up uses the same session
    made[0].event(("text", "because"))
    chat.submit("shorter")
    assert len(made) == 2 and made[0].stopped
    text, picture = made[1].sent[0]
    assert "because" in text and text.endswith("shorter") and picture
    made[0].event(("text", "LATE"))
    assert chat.messages[-1].text == ""
    made[1].event(("done", None))
    assert chat.messages[-1].failed
    s.model = "haiku"
    chat.retry()
    assert len(made) == 3
    made[2].event(("failed", "limit"))
    assert chat.messages[-1].text == "limit"
    assert len([m for m in chat.messages if m.text == "shorter"]) == 1
    s.answer_right_away = False
    chat.received(shot)
    assert chat.messages == [] and chat.waiting is shot
    chat.submit("help")
    assert made[-1].sent[0] == ("help", True)
    chat.stop()
    assert chat.messages[-1].text == "Stopped." and not chat.busy and made[-1].stopped


def test_missing_claude():
    def make(*_):
        raise FileNotFoundError(claude.NOT_INSTALLED)
    chat = Chat(st.Settings(), make)
    chat.submit("hi")
    assert chat.messages[-1].text == claude.NOT_INSTALLED and not chat.busy


def test_prompt():
    assert system_prompt(st.Settings()).startswith("You are Athena")
    assert "DRAW:" in system_prompt(st.Settings())
    assert "DRAW:" not in system_prompt(st.Settings(point=False)) and "DRAW:" not in system_prompt(st.Settings(), can_draw=False)
    assert "DO:" not in system_prompt(st.Settings())
