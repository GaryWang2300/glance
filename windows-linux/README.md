# Glance for Windows and Linux

> **Experimental.** Nobody has used this on a real Windows or Linux computer yet. If you try it, please [open an issue](https://github.com/GaryWang2300/glance/issues) and say what happened.

Glance looks at your screen when you ask, and helps with the problem on it.

This is a simpler, separate version of the [Mac app](../README.md). **It can't click, type or open things for you.** It looks, explains and points.

## Set it up on Windows

1. Install Claude Code with [Anthropic's setup guide](https://code.claude.com/docs/en/setup). Use the PowerShell or CMD command there, not npm. Then run `claude` in a terminal and sign in with your own Claude account.
2. Install [Python](https://www.python.org/downloads/) 3.11 or later.
3. [Download the ZIP file](https://github.com/GaryWang2300/glance/archive/refs/heads/windows-linux.zip) and extract it.
4. Open the `windows-linux` folder, right-click an empty space, and choose **Open in Terminal**. Then run:

   ```powershell
   py -m venv .venv
   .venv\Scripts\pip install .
   .venv\Scripts\glance
   ```

## Set it up on Linux

These steps are for Ubuntu and Debian. Other systems have the same tools under similar names.

1. Install Claude Code with [Anthropic's setup guide](https://code.claude.com/docs/en/setup). Then run `claude` in a terminal and sign in with your own Claude account.
2. Install the tools Glance needs:

   ```sh
   sudo apt install python3-venv python3-tk libportaudio2 wl-clipboard
   ```

3. Download the ZIP as above, open a terminal in the `windows-linux` folder, and run:

   ```sh
   python3 -m venv .venv
   .venv/bin/pip install .
   .venv/bin/glance
   ```

**On Wayland,** which many newer systems use, apps can't take pictures of the screen or have their own shortcuts. Instead, take a screenshot with your system's tool, copy it, and click **Use copied picture** in Glance.

## Use it

| To | Do this |
|---|---|
| Get help with the window you're in | Click the star on the floating button, or press Ctrl+Alt+G |
| Get help with part of the screen | Click the dashed square, or press Ctrl+Alt+R, and drag a box |
| Talk | Hold the star, or hold **Hold to talk** in the chat, then let go |
| Talk without touching anything | Turn on **Listen for “Hey Glance”** in Settings, then say “Hey Glance” and your question |
| Change your mind | Say or type something new while it answers |
| See it on your screen | Ask it to circle, point or show you where. Clicks pass through the drawings. Say “Hey Glance, clear” to remove them |
| Ask more | Type in the chat and press Enter |
| Stop an answer | Press Esc in the chat, or say “Hey Glance, stop” |
| Move the floating button | Drag it |
| Quit | Right-click the floating button |

The first time you talk, it downloads a speech model of about 650 MB. It understands English only.

In Settings you can change the AI, help style, shortcuts and the name it answers to. If Ctrl+Alt types special letters on your keyboard, pick a different shortcut there.

## Privacy

- Pictures and questions are sent to Anthropic, through Claude Code and your own Claude plan. They count toward your limits.
- A picture is taken only when you ask. **It shows what is on the screen there, so a window covering part of yours is in it too.** You can see each picture in the chat.
- Glance uses the Claude account you signed in to on your own computer. It has no account or key of its own.
- Speech is turned into text on your computer. Only the text is sent.
- “Hey Glance” is off until you turn it on. Then the microphone stays on, and what it hears stays on your computer until you say the name. After that, your question and a picture of your window are sent. Anyone in the room can use it.
- It's built to stop listening while the computer is locked, but that hasn't been tested. On Linux it depends on your desktop. Turn it off if that matters to you.
- Glance doesn't save pictures, sound or chats.

AI makes mistakes, so check answers that matter.

## Known limits

- It hasn't been tried with display scaling above 100% or with several screens.
- There is no menu bar or tray icon. If you turn off the floating button, closing the chat quits Glance.

## Tests

```sh
pip install ".[test]"
python -m pytest
```

GitHub also runs the whole app on Windows and Linux, with stand-ins for Claude and the microphone. See `tests/e2e.py`.

## License

[MIT](../LICENSE). See [CREDITS](CREDITS.md) for the parts made by others.

Glance is an independent project. It isn't made or endorsed by Anthropic.
