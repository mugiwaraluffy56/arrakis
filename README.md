<p align="center">
  <img src="docs/images/icon.png" width="112" height="112" alt="Arrakis app icon">
</p>

<h1 align="center">Arrakis</h1>

<p align="center">
  Draw your prompt. Sketch on your iPad; Claude Code or Codex on your Mac sees it live and can draw back.
  <br>
  <a href="https://mugiwaraluffy56.github.io/arrakis/">Website</a> ·
  <a href="#install">Install</a> ·
  <a href="docs/mcp.md">MCP tools</a> ·
  <a href="docs/README.md">Design docs</a>
</p>

<p align="center">
  <a href="https://github.com/mugiwaraluffy56/arrakis/actions/workflows/ci.yml"><img src="https://github.com/mugiwaraluffy56/arrakis/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/mugiwaraluffy56/arrakis/releases"><img src="https://img.shields.io/github/v/release/mugiwaraluffy56/arrakis?sort=semver" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="MIT license"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/demo-dark.png">
    <img src="docs/images/demo-light.png" width="720" alt="An iPad canvas where a Save button is circled and an arrow says &quot;move it up here&quot;, each mark numbered. Below, the agent's terminal lists the numbered marks and replies with a blue box on the canvas asking &quot;here, next to the title?&quot;">
  </picture>
</p>

## What it is

Arrakis connects an iPad and a coding agent on your Mac.

- **iPad app.** An infinite PencilKit canvas. Whatever you draw streams to your Mac as you draw. Import a screenshot or receive one from your agent and mark it up. **Done** saves a version with a read receipt.
- **Mac app.** A menu bar app that pairs with the iPad over your local network and shows what your agent last saw.
- **`arrakis-mcp`.** An MCP server, so Claude Code, Codex or any MCP client can read the canvas and talk back.

Your agent is never started or interrupted by Arrakis. You prompt it ("implement my sketch", "check it out") and it pulls the canvas.

## What your agent gets

| Tool | What it does |
|---|---|
| `get_sketch` | The canvas as it is now: tight crops of where you drew (max 1600 px), each mark numbered in drawing order, new marks flagged, your note, what is on your iPad screen, and screenshot context. |
| `wait_for_changes` | Waits (up to 2 minutes) for you to draw and pause, then returns only the new marks. For "watch while I sketch." |
| `send_to_ipad` | Sends a PNG or JPEG to the iPad. It opens as a new canvas to draw on. |
| `draw_on_canvas` | Draws rectangles, ellipses, arrows, lines and labels on your canvas, in blue, on a separate layer you can hide or clear. |
| `list_sketches` | Sketches saved with Done, and whether an agent has read them. |

Numbered marks mean "this one, and this one" works: strokes drawn close together in time and place become one mark, numbered in the order you drew them. Details in [docs/mcp.md](docs/mcp.md).

## Install

Requirements: a Mac with macOS 15 or later and Xcode 16 or later (tested with Xcode 27.1), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and an iPad with iPadOS 18 or later.

**1. Mac app and MCP server**

```bash
git clone https://github.com/mugiwaraluffy56/arrakis
cd arrakis
scripts/install.sh --claude --codex   # drop the flags to skip registering with Claude Code / Codex
```

This installs `Arrakis.app` to `~/Applications` and the server to `~/Library/Application Support/Arrakis/bin/arrakis-mcp`. The Mac app opens at login by default.

**2. iPad app**

Connect the iPad by cable, unlock it, then:

```bash
scripts/install-ipad.sh YOUR_TEAM_ID   # Xcode → Settings → Accounts → your team
```

A free Apple ID (Personal Team) works. Its builds expire after 7 days; run the script again to renew. On first install, trust your developer profile on the iPad under **Settings → General → VPN & Device Management**. Prefer Xcode? Run `xcodegen generate && open Arrakis.xcodeproj`, choose the **ArrakisPad** scheme, set your team and press Run.

**3. Pair**

On the Mac, open Arrakis and choose **Pair iPad…**. On the iPad, open **Settings → Scan pairing code**.

**Other MCP clients** (Cursor, VS Code, Windsurf, Zed, Gemini CLI): add a stdio server with the command `~/Library/Application Support/Arrakis/bin/arrakis-mcp`. To keep one repo's sketches separate, start that repo's server with `--project <name>` and pick the same project in the iPad's Done sheet.

**Uninstall**: `scripts/uninstall.sh` removes the Mac app, the MCP server and its Claude Code and Codex entries. Add `--purge` to also delete your sketches and the pairing key.

## Use

1. Draw on the iPad. The corner shows **Live** while your Mac is receiving the canvas.
2. Ask your agent: "implement my sketch." It sees the canvas as it is right now.
3. Let it show you the result. To screenshot a web page it can run the Playwright helper, then `send_to_ipad`:
   ```bash
   node integrations/playwright/capture.mjs --url http://localhost:3000 --out /tmp/shot.png
   ```
4. Mark up the screenshot and say "check it out." The agent may answer with blue marks on your canvas; hide or remove them from the card at the top.

## Privacy

The iPad and Mac talk directly over your local network, encrypted with TLS using a key shared through the pairing QR code. Nothing goes to a server. Sketches live in `~/Library/Application Support/Arrakis` on the Mac and in the app's storage on the iPad. See [docs/security.md](docs/security.md).

## Develop

```bash
swift test                                         # core, protocol, TLS link and MCP tool tests
(cd integrations/playwright && npm install && npm test)
xcodegen generate
xcodebuild -scheme ArrakisMac build
xcodebuild -scheme ArrakisPad -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
scripts/make-icons.sh                              # regenerate icon assets and previews from brand/
```

Layout: `Sources/` holds the shared Swift packages (core, wire protocol, transport, host, client, MCP), `apps/` the iPad and Mac apps, `mcp/` the server entry point, `web/` the website, `brand/` the logo and app icon. The design docs, decision log and protocol spec are in [docs/](docs/README.md).

## Contributing

Bug reports, ideas and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md); report security issues privately as described in [SECURITY.md](SECURITY.md). Changes are listed in the [changelog](CHANGELOG.md).

## License

[MIT](LICENSE)
