# AgentScreensaver

A native, pitch-black macOS ambient screensaver for **OpenCode** & **T3 Code** sessions — designed for Mini-LED XDR / OLED MacBook displays.

Instead of turning your brightness down and constantly peeking back at your laptop to see whether your coding agents are still running, waiting on input, or done, hit **`⌘⇧A`** to drop your screen into pure `#000000` black with a quiet, living **Neural Field** overview.

## Highlights

- **Pure `#000000` Mini-LED friendly** — No cards, no borders, no chips. Almost all Mini-LED local dimming zones stay completely off.
- **Glanceable from across the room:**
  - **Amber double-pulse (pinned to top):** Agent is waiting for your answer / approval.
  - **Cyan–violet breath:** Agent is actively working.
  - **Soft emerald:** Recently finished (stays visible for 30 minutes).
- **Zero clutter, just the essentials:** Project & session name, current step or open question, last 3 edited filenames, live elapsed timer, and session/daily token counts.
- **Instant workflow:**
  - **`⌘⇧A`** (or click the menu bar dot) toggles the ambient screensaver — no lock screen / Touch ID friction.
  - **Click any session** to dismiss and bring **T3 Code** straight to the front.
  - **`↑` / `↓`** adjusts ambient brightness live (`25%` – `100%`).
  - **Any other key or clicking empty space** exits immediately.
- **100% local & native Swift:** Reads `~/.local/share/opencode/opencode.db` in read-only SQLite mode. Zero dependencies, ~20 MB RAM, 120Hz ProMotion smooth.
- **Optional menu bar toggles:** Auto-start after idle (`1–10 min`) and optional sleep prevention while agents are working (off by default if you already use Amphetamine).

## Build & Install

Requires macOS 14+ and Swift (Xcode Command Line Tools).

```bash
git clone https://github.com/maxcodefaster/AgentScreensaver.git
cd AgentScreensaver
chmod +x build-app.sh
./build-app.sh
```

This compiles a release binary, packages `~/Applications/AgentScreensaver.app`, and launches it into your menu bar.

## License

MIT
