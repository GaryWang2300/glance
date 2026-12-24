# Glance

A small Mac helper that looks at your screen when you ask, and helps with the problem on it. It can also do things for you, and it asks before risky steps.

<img src="docs/chat.png" width="320" alt="Glance solving an equation from a picture of the screen"> <img src="docs/ask-first.png" width="320" alt="Glance asking before it clicks Send">

## What it does

| To | Do this |
|---|---|
| Get help with the window you're in | Click the floating button, or press ⌥⌘G |
| Get help with part of the screen | Click the second button and drag a box, or press ⌥⌘R |
| Talk | Hold the floating button or ⌥⌘A, then let go |
| Talk without touching anything | Turn on **Listen for “Hey Glance”** in Settings, then say “Hey Glance” and what you want |
| See what it hears and does | Look at the small bar at the top of the screen. It leaves by itself, and one button opens the full chat |
| See it on your screen | Say or type “circle the mistake” or “show me where to click”. It draws circles, boxes, arrows and notes, and clicks pass through them. Say “Hey Glance, clear” or scroll to remove them |
| Change course while it works | Type or say something new. It drops the steps it had left and remembers the job. |
| Type a question | Click the Dock icon, or pull out the tab on the side of the screen |
| Stop | Press Esc twice, or say “Hey Glance, stop” |

The name it answers to, colors, sizes, places, shortcuts and help style can all be changed in Settings.

To install it, see [How to set it up](#how-to-set-it-up) at the bottom.

## Privacy

- Glance uses the Claude account you signed in to on your own Mac. It has no account or key of its own, and nobody else's is involved.
- Pictures of your screen and your words are sent to Anthropic, through Claude Code. While Glance does a job for you, it takes a new picture after each step.
- Speech is turned into text on your Mac. The first time you talk, the speech model is downloaded from Hugging Face.
- “Hey Glance” is off until you turn it on. Then the microphone stays on, and what it hears stays on your Mac until you say the name. After that, your request and a picture of your window are sent. It's built to stop listening while the Mac is locked, and your Mac won't go to sleep by itself while it listens.
- Glance doesn't save pictures, sound or chats.

## Safety

Glance asks before it sends, closes, deletes, buys, submits or opens a website. It can do several safe steps in a row, and checks each one again right before it happens. These checks look for risky words, keys and apps, so **they can miss something**. AI also makes mistakes, and text on the screen can try to trick it. Watch it while it works, and don't use it for anything you couldn't undo. With “Hey Glance” on, anyone in the room can give it a job.

The rules are in [`Action.swift`](Sources/Glance/Action.swift).

## Tests

`./test.sh` runs the checks. `./test.sh live livejob voice wake panel` also asks Claude some made-up questions, which uses a little of your limit.

## License

[MIT](LICENSE). See [CREDITS](CREDITS.md) for the parts made by others.

Glance is an independent project. It isn't made or endorsed by Anthropic.

## How to set it up

There is no ready-made download. You build it on your own Mac, which takes a few steps.

**You need:** a Mac with macOS 26 or later. It has only been tested on one Apple silicon Mac with macOS 27.

1. **Get Apple's build tools.** Install Xcode 26 or later from the App Store and open it once. Command Line Tools also work if they include a macOS 26 SDK.
2. **Get Claude Code.** Follow [Anthropic's setup guide](https://code.claude.com/docs/en/setup), then run `claude` in Terminal and sign in with your own Claude account. Glance runs Claude Code for every answer, so your use counts toward your own limits.
3. **Download Glance.** On this page, click **Code**, then **Download ZIP**, and open the ZIP.
4. **Build it.** In Terminal, type `cd ` with a space after it, drag the Glance folder into the window and press Return. Then run:

   ```sh
   zsh install.sh
   ```

   This puts Glance in Applications. It also makes a signing certificate that exists only on your Mac, in `~/Library/Application Support/Glance Signing`, so macOS remembers the permissions you give it.
5. **Open Glance** from Applications, then click the gear in the chat to open Settings.
6. **Allow the permissions** you want:
   - **Screen Recording** (General): takes a picture when you ask. Reopen Glance afterward.
   - **Microphone** (Voice and control): hears you while you hold the talk key, or for “Hey Glance” if you turn that on.
   - **Control your Mac** (Voice and control): clicks and types in other apps. On macOS 27.3 or later, open System Settings > Privacy & Security > System & App Protection Override, click **+**, pick Glance, then **Override System Protections**. On macOS 26 it's called Accessibility. macOS warns that an app with this permission can control your whole Mac and see what you type, so skip it if you only want answers.
7. **Try it.** Open any window and click the floating button.

**To update,** download it again and repeat step 4. Your settings stay.

**To remove it,** quit Glance, then delete it from Applications. Its settings are in `~/Library/Application Support/Glance`.
