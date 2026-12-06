# Jarvis

An always-on glass assistant for macOS. Press **⌥ Space** anywhere and a small floating chat bar
appears on top of whatever you are doing. It answers with Claude through Claude Code on your Mac,
using your existing Claude sign-in — no API key, no separate account.

Website: https://jarvis-for-claude.vercel.app

![Jarvis chat window](docs/chat.png)

![Jarvis bar with the model slider](docs/bar.png)

> Unofficial hobby project. Not affiliated with or endorsed by Anthropic.
> The interface is in English or German, picked automatically from your Mac's preferred language.

## What it does

- **⌥ Space** shows or hides the bar from anywhere. It floats above all windows and full-screen apps.
- The bar grows into a small chat window once you ask something. Drag it anywhere, resize it,
  press **Esc** to put it away. It reopens in the size and place you left it, always inside the screen.
- The message field wraps long text and grows line by line as you type; after about ten lines it scrolls inside.
- **Model slider**: one small box to pick Haiku, Sonnet, Opus or Fable. Reasoning effort is fixed to medium.
- **Toolbar** (the button at the bottom left of the bar) opens a fixed glass toolbar at the left edge of the screen:
  - **Hand over to Claude** (the highlighted button at the top) — opens the conversation so far as a new chat
    in the Claude desktop app, so you can continue there. Long conversations are put in the clipboard instead,
    ready to paste. While the screen is shared, a fresh picture of it is copied as well.
  - **Area screenshot** — drag a rectangle, the picture lands in the chat as context.
  - **Live screen sharing** — every question you ask carries a fresh picture of your screen
    (a still image per question, not a video stream; Jarvis's own windows are left out).
  - **Mark text** — text you select in any app lands in the chat as context.
- Answers stream in with Markdown, code blocks and tables. Jarvis can search the web and read web pages.
- A normal Mac app: it sits in the Dock (click the icon to bring up the chat) and in the menu bar (**J**).
  Closing the chat window (Esc or ✕) only hides it; quit with **⌘Q**, the Dock icon's menu, or the **J** menu.
  Optional "start at login".
- **First-run help**: if Claude Code is missing or not signed in yet, Jarvis shows a short setup card
  instead of an error, with a button to get Claude Code or to sign in, and keeps your question for a retry.

<img src="docs/toolbar.png" width="112" alt="Jarvis toolbar">

## Requirements

- macOS 14 (Sonoma) or newer
- [Claude Code](https://claude.com/claude-code) installed and signed in, with a Claude plan that
  includes Claude Code. Jarvis starts the local `claude` command line tool in the background.
  It can use the copy of `claude` that the Claude desktop app bundles, but the sign-in has to exist for
  the command line tool; having only the Claude desktop app is not verified to be enough.
- If something is missing, Jarvis tells you in the chat window: **Get Claude Code** opens the download page,
  **Connect Claude** opens Terminal with `claude` so you can sign in (type `/login` if it does not ask),
  and **Try again** sends your question once you are set up.

## Install

### Build it yourself (recommended)

You need the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/Davosch555/jarvis.git
cd jarvis
./build.sh
open build/Jarvis.app
```

Move `build/Jarvis.app` to your Applications folder if you want to keep it.

### Download

Grab `Jarvis-macos-arm64.zip` from the [latest release](https://github.com/Davosch555/jarvis/releases/latest)
(Apple Silicon only) and unzip it. The app is not notarized by Apple, so macOS will refuse to open it at first.
Either allow it under System Settings → Privacy & Security → "Open Anyway", or remove the download flag:

```bash
xattr -dr com.apple.quarantine Jarvis.app
```

## Permissions

Jarvis asks for these only when you first use the matching feature:

| Feature | macOS permission |
| --- | --- |
| Area screenshot, live screen sharing | Screen Recording (restart Jarvis once after granting) |
| Mark text | Accessibility. Without it, select text and press ⌘C — that works too. |

The ⌥ Space shortcut needs no permission. If another app already uses ⌥ Space, change it there.

macOS ties these permissions to the exact build, so a rebuilt app asks again.
`STABLE_SIGNATURE=1 ./build.sh` avoids that while you are developing; read the note in
[build.sh](build.sh) before you use it.

## Keys

| Key | Action |
| --- | --- |
| ⌥ Space | Show / hide Jarvis |
| ↩ | Send |
| ⇧↩ or ⌥↩ | New line |
| Esc | Close the model box, then the toolbar, then the window |
| ⌘N | New chat |
| ⌘W | Hide the window |
| ⌘Q | Quit Jarvis |

## How it works

Jarvis is a small native app (Swift, AppKit + SwiftUI, no dependencies). For every chat it runs the
`claude` command line tool that is already on your Mac in non-interactive mode and streams the answer
into the window. It ignores your Claude Code settings and MCP servers, and gives the model only two
tools: web search and web fetch. It cannot read your files or run commands.

Screenshots and marked text are sent to Claude only as part of a question you ask. Jarvis itself stores
only the window position and the chosen model. The `claude` tool saves each conversation, **including the
screenshots and marked text sent with it**, in `~/.claude/projects/` (the folder whose name ends in
`Application-Support-Jarvis`). Jarvis deletes that file when the chat ends (New Chat or quitting Jarvis).
If Jarvis crashes or is force-quit, the file stays, and conversations from versions before 1.2.0 stay in
that folder until you delete them yourself.

Web pages: in a normal chat the model can open any web address it chooses. Once a chat contains something
from your screen (an area screenshot, live screen sharing or marked text), it may only open pages from
sites you typed yourself in that chat, plus a fixed list of documentation sites built into Claude Code;
web search keeps working. This stops a web page or on-screen text with hidden instructions from getting
your screen content sent to an address of its choosing. In chats without screen content, what you type can
still end up in an address the model opens, so don't paste secrets into a chat in which it reads untrusted
pages. A chat handed over to Claude stays in your clipboard (and may sync to your other devices) until you
copy something else. The download is not notarized by Apple, so check that it comes from this repository.

The glass look is the system blur (`NSVisualEffectView`) with highlights drawn on top in SwiftUI
(`Sources/Glass.swift`), so it runs on macOS 14 without the newer system glass APIs.

## Project layout

| File | Contents |
| --- | --- |
| `Sources/App.swift` | Hotkey, windows, menus, Dock |
| `Sources/ChatState.swift` | Conversation state, talking to the `claude` tool, first-run setup |
| `Sources/Views.swift` | Chat window, model box, toolbar |
| `Sources/Glass.swift` | Glass surfaces, buttons, slider, animations |
| `Sources/Editor.swift` | The growing message field |
| `Sources/Tools.swift` | Screenshots and marked text |
| `Sources/Markdown.swift` | Markdown rendering |
| `Sources/Language.swift` | English / German texts (`L(de, en)`) |
| `Sources/Transcript.swift` | Deleting a chat's `claude` transcript when the chat ends |
| `Resources/AppIcon.icns` | The app icon |
| `website/` | The website (static; `node website/build.mjs` regenerates the pages from `website/src`) |

## License

[MIT](LICENSE)

Claude and the Claude mark are trademarks of Anthropic. The mark on the hand-over button is not part of this
project: Jarvis reads it at run time from the Claude app installed on your Mac and shows a plain arrow if that
app is missing.
