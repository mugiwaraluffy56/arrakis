# Arrakis

Draw on your iPad, and your coding agent sees it. Your agent can send screenshots back to the iPad for you to mark up.

- **iPad app**: native PencilKit canvas. What you draw streams live to your Mac; **Done** saves a version.
- **Mac menu bar app**: pairs with the iPad over your local network (TLS with a key from a QR code) and stores sketches.
- **`arrakis-mcp`**: an MCP server for Claude Code, Codex or any MCP client, with five tools: `get_sketch` (smart crops, numbered marks in drawing order, only-new-strokes view), `wait_for_changes`, `send_to_ipad`, `draw_on_canvas` (point at things on the user's canvas on a separate layer) and `list_sketches`.

The agent is never woken or polled. You prompt it ("implement my sketch", "check it out") and it pulls the sketch.

## Install

Requirements: macOS 15+, Xcode 16+ (tested on 27.1), XcodeGen (`brew install xcodegen`), and iPadOS 18+.

```bash
scripts/install.sh --claude --codex   # Mac app + MCP server; drop the flags to skip agent registration
```

iPad:

```bash
scripts/install-ipad.sh <TEAM_ID>   # iPad on USB-C, unlocked; Team ID from Xcode → Settings → Accounts
```

First install only: on the iPad, trust your developer profile under **Settings → General → VPN & Device Management**. A free Personal Team build expires after 7 days; rerun the script to renew. (Or run `xcodegen generate && open Arrakis.xcodeproj`, pick the **ArrakisPad** scheme, set your Team and Run.)

On the Mac, open the Arrakis window (or the menu bar icon) and choose **Pair iPad…**. On the iPad, go to **Settings → Scan pairing code**. The Mac app starts at login by default (toggle in its window).

Other MCP clients (Cursor, VS Code, Windsurf, Zed, Gemini CLI): add a stdio server with command
`~/Library/Application Support/Arrakis/bin/arrakis-mcp`. To keep a repo's sketches separate, give that repo's agent
`--project <name>` and pick the same project in the iPad's Done sheet; servers without `--project` see everything.

## Use

1. Sketch on the iPad. The status bar shows **Live** while the canvas streams to your Mac.
2. Tell your agent "implement my sketch". It calls `get_sketch` and sees the canvas as it is now. (Optional: **Done** saves a version that shows up in History with a read receipt.)
3. The agent can capture the page:
   ```bash
   node integrations/playwright/capture.mjs --url http://localhost:3000 --out /abs/shot.png
   ```
   It then calls `send_to_ipad`. The screenshot opens on the iPad.
4. Mark it up and tell the agent "check it out".

## Develop

```bash
swift test                                     # core, protocol, TLS link, MCP tool tests
(cd integrations/playwright && npm install && npm test)
xcodegen generate
xcodebuild -scheme ArrakisMac build
xcodebuild -scheme ArrakisPad -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The design docs are in [docs/](docs/README.md), and the slices are tracked as GitHub issues #1–#12.
