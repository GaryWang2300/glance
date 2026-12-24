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
from glance.ears import Ears, is_stop, wake_words
from glance.text import Pointer, blocks, find_pointer, hide_pointer, inline, strip_name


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


def test_pointer():
    assert find_pointer("Press it.\nPOINT: 100, 200, 300, 400, Save, then close") == Pointer(0.1, 0.2, 0.3, 0.4, "Save, then close")
    assert find_pointer("POINT: 300, 200, 100, 400, x") is None
    assert find_pointer("POINT: 1, 2, 3") is None
    assert Pointer(0, 0, 0.5, 0.25, "").on_screen((100, 200, 400, 400)) == (100, 200, 200, 100)
    for text in ("Press it.\nPOINT: 1, 2, 3, 4, x", "Press it.\nPOI", 'Press it.\nDO: {"action":"look"}'):
        assert hide_pointer(text) == "Press it."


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

    chat = Chat(s, make, on_point=lambda *a: points.append(a))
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
    assert "POINT:" not in system_prompt(st.Settings(point=False))
    assert "DO:" not in system_prompt(st.Settings())
