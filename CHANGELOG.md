# Changelog

All notable changes to Arrakis. Versions follow [Semantic Versioning](https://semver.org); before 1.0, minor versions may change tool output and storage formats.

## [0.1.0] - 2026-12-23

First public release. Built from source with Xcode; see the [README](README.md#install).

### iPad app

- Ink canvas with pencil, marker, eraser and lasso, undo and redo, pan and zoom, and autosave. Works offline.
- Live sync: the canvas streams to the Mac while you draw, including what is on screen.
- **Done** saves a durable version with a note and sends it to the Mac. The status reads Saved on iPad, then Sending, then On Mac.
- Inbox for screenshots from your agent. Each one opens as a new canvas you can mark up and send back.
- The agent's annotations appear in blue on their own layer, which you can hide or clear.
- Multiple canvases, project tags, motion storyboards, history and export.
- Light and dark mode.

### Mac app

- Menu bar app that pairs with the iPad through a QR code.
- Shows the live canvas and when an agent last looked, and whether Claude Code and Codex are connected.
- Sends a file or a captured window to the iPad.

### Agent tools (MCP)

- `get_sketch`: the canvas cropped to your ink, capped at 1600 px, with marks numbered in drawing order. It can also return only what is on screen, only what changed, or the full canvas.
- `wait_for_changes`: waits for you to draw and pause, then returns only the new marks.
- `send_to_ipad`: sends a PNG or JPEG to the iPad as a new canvas.
- `draw_on_canvas`: draws rectangles, ellipses, arrows, lines and labels on your canvas.
- `list_sketches`: lists saved sketches and whether an agent has read them.
- The server falls back to read-only mode when storage can't be written.
- Arrakis never starts or steers an agent.

### Connection and security

- iPad and Mac talk directly over the local network using TLS with a pre-shared key from pairing.
- The key is stored in the Keychain. Unpairing rotates it.
- Discovery is over Bonjour, with a manual host:port fallback. The link reconnects after network changes and sleep.

### Tooling

- `scripts/install.sh` installs the Mac app and registers the MCP server with Claude Code and Codex.
- `scripts/install-ipad.sh` installs the iPad app.
- `scripts/uninstall.sh` reverses the Mac install.
- Playwright capture helper for screenshots with viewport, DPR and git metadata.
- CI runs the Swift tests and builds both apps.

[0.1.0]: https://github.com/mugiwaraluffy56/arrakis/releases/tag/v0.1.0
