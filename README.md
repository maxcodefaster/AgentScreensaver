# AgentScreensaver

A tiny, invisible native macOS ambient screensaver for **OpenCode** & **T3 Code** sessions — just 3 Swift files, zero dependencies, no menu bar clutter.

Hit **`⌘⇧A`** (or step away for 3 minutes) and your screen drops into pure `#000000` black while automatically dimming the hardware backlight, showing a calm **Neural Field** live status of your coding agents.

## Highlights

- **Zero clutter** — No Dock icon, no menu bar icon, no cards, no chips.
- **Automatic hardware backlight dimming** — Automatically dims your MacBook's real display backlight (huge on IPS MacBook Airs, whisper-dark on Mini-LED MacBook Pros) and restores your exact previous brightness on exit.
- **Adaptive density:**
  - **1 active session → Solo Focus:** Opens up into a couch-readable view with a 4-step fading activity trail and live `git diff` file stats (`+add −del`).
  - **2+ active sessions → Compact Neural Field:** Clean, quiet multi-agent overview.
- **Glanceable from across the room:**
  - **Amber double-pulse (top):** Agent is actively waiting on a question / input.
  - **Cyan–violet breath:** Agent is working.
  - **Soft emerald:** Finished (stays visible for 30 minutes).
- **Controls:**
  - **`⌘⇧A`** — Enable or disable the screensaver globally (shows a brief floating HUD pill).
  - **Auto-pauses during video & calls** — Respects macOS display-sleep assertions from browsers/players (Safari, Chrome, VLC, IINA, Zoom, etc.) while still working alongside Amphetamine.
  - **Click any session** — Dismiss & bring **T3 Code** to the front.
  - **`↑` / `↓`** — Adjust real hardware backlight level live (`3%` – `100%`).
  - **Any other key / click empty black** — Dismiss instantly.
- **Auto-starts on login** via a macOS `LaunchAgent` installed by `./build-app.sh`.

## Install & Update

Requires macOS 14+ and Swift (Xcode Command Line Tools).

```bash
git clone https://github.com/maxcodefaster/AgentScreensaver.git
cd AgentScreensaver
./build-app.sh
```

To update later: `git pull && ./build-app.sh`.

## Optional: Philips Hue Beacon

Drop a local `~/Library/Application Support/AgentScreensaver/hue.json` to turn any Hue color light into a calm ambient status beacon (100% local Hue API v2, automatically restores your previous light state 15s after completion):

```json
{
  "bridgeHost": "<bridge-id>.local",
  "appKey": "<hue-application-key>",
  "lightId": "<light-uuid>",
  "referenceLightId": "<optional-room-light-uuid-to-match-on-restore>",
  "allowTurnOnWhenOff": false
}
```

## Configuration (optional)

```bash
# Change idle auto-start timeout in minutes (default: 3, set 0 to disable)
defaults write com.maxcodefaster.agentscreensaver idleMinutes 5

# Uninstall LaunchAgent
launchctl bootout "gui/$(id -u)/com.maxcodefaster.agentscreensaver"
rm -f ~/Library/LaunchAgents/com.maxcodefaster.agentscreensaver.plist
rm -rf ~/Applications/AgentScreensaver.app
```

## License

MIT
