# Architecture

## Topology

```mermaid
flowchart LR
  P[iPad app<br/>PencilKit canvas + local files] <-->|Bonjour + TLS-PSK<br/>framed duplex| H[Mac menu bar app<br/>HostService]
  H -->|writes| S[(snapshots/)]
  O[(outbox/)] -->|polled| H
  M[arrakis-mcp<br/>stdio] -->|reads| S
  M -->|writes| O
  M -->|appends| R[(reads.jsonl)]
  R -->|relayed as snapshot.read| H
  A1[Codex] <-->|stdio| M
  A2[Claude Code] <-->|stdio| M
  A3[Any MCP client] <-->|stdio| M
  PW[Playwright helper] -->|png + capture.json| A1
```

- **iPad app** owns drawing and drafts. Done freezes a snapshot locally, then uploads it. It downloads images agents sent.
- **Mac app** owns the iPad connection. It is the only writer of `snapshots/`, `incoming/`, `sent/` and `status.json`.
- **MCP server** is started by each agent client over stdio. It reads `snapshots/` and `live/`, writes `outbox/` and `annotations/`, appends `reads.jsonl`. It never touches the network, and works when the Mac app is not running (sends queue until it is).
- Several MCP processes are safe at once: snapshots are immutable, outbox entries are new UUID directories published by atomic rename, and read receipts are single `O_APPEND` writes.

## Storage directory (Mac)

`~/Library/Application Support/Arrakis/` (mode 0700; override with `ARRAKIS_HOME`):

```text
snapshots/<snapshotId>/   manifest.json, composite.png, original.png (when annotating an image)
outbox/<imageId>/         manifest.json, image.png|jpg   (waiting for the iPad)
sent/<imageId>/           same, after the iPad acknowledged
live/<snapshotId>/        newest in-progress canvas streamed while drawing (two newest kept)
annotations/<canvasId>.json  the agent's draw_on_canvas layer for that canvas (newest replaces; empty = cleared)
incoming/<sha256>[.part]  partial and verified uploads before commit
reads.jsonl               {snapshotId, readAt} per get_sketch call
status.json               {hostRunning, ipadConnected, deviceName, pid, updatedAt}
projects.json             project tags announced by `arrakis-mcp --project`
bin/arrakis-mcp           installed by scripts/install.sh
```

## iPad storage

`Application Support/Arrakis/`:

```text
canvases/<canvasId>/   canvas.json (document), drawing.data (PKDrawing), base.png|jpg (locked base image)
sync/pending/<id>/     frozen snapshots not yet ACKed (item.json + files)
sync/history/<id>/     ACKed snapshots with status (onMac / seen)
sync/inbox/<imageId>/  agent images + item.json (received/opened)
sync/inbox-parts/      partial downloads
sync/agent/<canvasId>.json  agent annotation layer as received (cleared by the user = same layerId, no marks)
```

## Repository layout

```text
Package.swift                 Swift package: libraries, MCP executable, tests
Sources/
  ArrakisCore/                models, atomic file store, snapshot/outbox stores, image tools, DOM matcher, Keychain
  ArrakisProtocol/            framing, wire messages, pairing payload
  ArrakisTransport/           Network.framework TLS-PSK listener/connection
  ArrakisHost/                Mac HostService (actor)
  ArrakisClient/              iPad SyncClient (actor) + ClientStore
  ArrakisMCP/                 MCP tool implementations
mcp/arrakis-mcp/              stdio executable
apps/macOS/Arrakis/           menu bar app (SwiftUI, ScreenCaptureKit)
apps/iPad/Arrakis/            iPad app (SwiftUI + PencilKit, VisionKit)
integrations/playwright/      capture.mjs helper (F08)
Tests/                        Swift Testing suites (core, protocol, link over real TLS, MCP)
scripts/install.sh            build + install Mac app and MCP server
scripts/install-ipad.sh       build + install the iPad app on a plugged-in iPad
scripts/uninstall.sh          remove the Mac app, MCP server and client entries (--purge: data + key)
.github/workflows/            CI (swift test, both app builds) and the Pages deploy
project.yml                   XcodeGen spec for both apps (`xcodegen generate`)
```

Swift 6 language mode with complete strict concurrency. Services are actors; UI models are `@MainActor @Observable`. No singletons beyond what Apple frameworks require, no event bus.

## Install

- Mac: `scripts/install.sh [--claude] [--codex]` builds the MCP server into `~/Library/Application Support/Arrakis/bin/`, builds the app into `~/Applications/Arrakis.app`, optionally registers the MCP server with Claude Code (user scope) and Codex, and starts the app.
- Uninstall (Mac): `scripts/uninstall.sh` quits and removes the app and `bin/arrakis-mcp`, removes the Claude Code entry and the `[mcp_servers.arrakis]` table from `~/.codex/config.toml` (keeping a backup), and keeps sketches and the pairing key unless `--purge` is given.
- iPad: `xcodegen generate`, open `Arrakis.xcodeproj`, select the `ArrakisPad` scheme and your iPad, set your team, Run. Free provisioning expires after 7 days; reinstalling keeps app data.
- Minimum OS: iPadOS 18, macOS 15. Built and tested with Xcode 27.1 on macOS 26.6.

## Lifecycle

- The Mac app is a user-level menu bar app (`LSUIElement`). Optional launch at login via `SMAppService`. Quit stops the listener and marks `status.json` not running.
- Mac sleep drops connections; on wake the listener is still bound and the iPad reconnects.
- The iPad syncs only while active. Background: the sync client stops; drafts are already on disk (autosave 250 ms after each change and on disappear).
