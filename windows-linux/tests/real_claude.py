"""Checks that the real Claude Code starts with Glance's options. It isn't signed in, so it should ask for that."""
import queue
import sys

from glance.claude import ClaudeSession, problem, program

print("program:", program())
events = queue.Queue()
session = ClaudeSession("haiku", "Line one.\nLine \"two\" with 100% & <signs>.", events.put)
session.send("hi", None)
kind, text = events.get(timeout=60)
session.stop()
print("problem:", problem())
print("answer:", kind, text)
sys.exit(not (kind == "failed" and "isn't signed in" in text and "isn't signed in" in (problem() or "")))
