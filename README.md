# Arrakis

Draw on your iPad, and your coding agent sees it. Your agent can send screenshots back to the iPad for you to mark up.

- **iPad app**: native PencilKit canvas. Draw, tap **Done**, and the sketch goes to your Mac.
- **Mac menu bar app**: pairs with the iPad over your local network (TLS with a key from a QR code) and stores sketches.
- **`arrakis-mcp`**: an MCP server for Claude Code, Codex or any MCP client, with three tools: `get_sketch`, `send_to_ipad` and `list_sketches`.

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

On the Mac, open the menu bar icon and choose **Pair iPad…**. On the iPad, go to **Settings → Scan pairing code**.

## Use

1. Sketch on the iPad and tap **Done**. Check the preview, then tap **Send**.
2. Tell your agent "implement my sketch". It calls `get_sketch`.
3. The agent can capture the page:
   ```bash
   node integrations/playwright/capture.mjs --url http://localhost:3000 --out /abs/shot.png
   ```
   It then calls `send_to_ipad`. The screenshot appears in the iPad inbox.
4. Mark up the screenshot, tap **Done**, and tell the agent "check it out".

## Develop

```bash
swift test                                     # core, protocol, TLS link, MCP tool tests
(cd integrations/playwright && npm install && npm test)
xcodegen generate
xcodebuild -scheme ArrakisMac build
xcodebuild -scheme ArrakisPad -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The design docs are in [docs/](docs/README.md), and the slices are tracked as GitHub issues #1–#12.
