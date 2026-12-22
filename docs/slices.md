# FBX vertical slices

Each slice ships end-to-end behavior, failure handling and tests, building on the previous working slice. Incomplete features stay hidden. Each slice is tracked as a GitHub issue.

| Slice | Priority | Title | Issue |
|---|---|---|---|
| F00 | P0 gate | Risk spike: one real round trip | #1 |
| F01 | P0 | Pairing, discovery and reconnect | #2 |
| F02 | P0 | Native canvas with local storage | #3 |
| F03 | P0 | Done → snapshot on Mac | #4 |
| F04 | P0 | MCP `get_sketch` and `list_sketches` | #5 |
| F05 | P0 | `send_to_ipad`, inbox and screenshot annotation | #6 |
| F06 | P0 release gate | Reliability, history and export | #7 |
| F07 | — | ~~Visual tools and precision~~ (dropped) | #8 |
| F08 | P1 | Browser capture helper and DOM anchors | #9 |
| F09 | P1 | Mac menu bar send / capture | #10 |
| F10 | P1 | Multi-project routing | #11 |
| F11 | P2 | Motion storyboard | #12 |

---

### F00 — Risk spike: one real round trip (P0 gate)

- **Feature:** minimal iPad PencilKit canvas, Mac host, MCP server with `get_sketch` and `send_to_ipad`, deployed to the physical iPad and Mac.
- **Behavior:** read device OS versions and set minimum targets; verify Personal Team signing; verify TLS-PSK on Network.framework between physical devices; verify Codex and Claude Code both deliver MCP image content to the model.
- **Experience:** unpolished; one canvas, a Done button, an inbox list.
- **Acceptance:** freehand stroke on iPad → Done → Claude Code `get_sketch` describes it correctly; same with Codex; agent `send_to_ipad` screenshot appears on iPad, gets annotated, and the agent reads the annotation. Timings and every missing capability recorded in `docs/f00-findings.md`.

### F01 — Pairing, discovery and reconnect (P0)

- **Feature:** menu bar QR pairing, Bonjour discovery, Keychain storage, unpair/forget.
- **Behavior:** PSK rotation on unpair, manual `host:port` fallback, reconnect on IP change and Mac wake, local network permission handling.
- **Experience:** three-step onboarding, always-visible connection state.
- **Acceptance:** pair real devices; 5 disconnect/reconnect cycles; device without key fails handshake; unpair blocks old key; both apps restart and keep pairing.

### F02 — Native canvas with local storage (P0)

- **Feature:** draw, erase, lasso, undo/redo, color/width, text notes, pan/zoom, autosave, multiple canvases.
- **Behavior:** works with no network; atomic saves; restores after process kill; rotation keeps content and zoom.
- **Experience:** immediate pencil response, finger pans, full-screen mode, no blocking dialogs.
- **Acceptance:** 10 minutes of offline sketching, rotate, zoom, kill and relaunch; drawing data and render identical; pressure, erase, undo/redo and memory pressure tested on device.

### F03 — Done → snapshot on Mac (P0)

- **Feature:** Done bar with note and preview of the exact composite, snapshot upload, Mac storage.
- **Behavior:** composite rendering, pending queue, offer/need/chunk/ack, dedupe by ID + hash, resume interrupted files, ACK only after atomic rename.
- **Experience:** *Saved on iPad → Sending → On Mac* status; offline banner.
- **Acceptance:** randomized Wi-Fi drops and lost ACKs produce exactly one complete snapshot per Done; no partial directories visible; queue survives app kill.

### F04 — MCP `get_sketch` and `list_sketches` (P0)

- **Feature:** full tool contracts from [mcp.md](mcp.md), region crop, original image, read receipts, client setup instructions in the menu bar.
- **Behavior:** reads only `snapshots/`; "already read" flag; path-fallback for clients without image results; read receipt relayed to iPad as "Seen by agent".
- **Experience:** user types "implement my sketch" in Codex or Claude Code and the agent sees the drawing.
- **Acceptance:** draw a dashboard sketch, agent implements it in a real repo; both clients verified; empty store and repeated reads handled; MCP Inspector contract tests pass.

### F05 — `send_to_ipad`, inbox and screenshot annotation (P0)

- **Feature:** `send_to_ipad` tool, outbox watching, iPad inbox, review canvas with locked base image, original/annotated toggle, `replyTo` linkage.
- **Behavior:** file validation, outbox dedupe, delivery to offline iPad on reconnect, exact transforms across zoom and rotation, DPR metadata preserved.
- **Experience:** badge without focus stealing, one tap to annotate, Done sends the annotation.
- **Acceptance:** agent builds UI, sends screenshot; user circles a button and draws its new position; "check it out" → agent moves it and sends a second screenshot; before/after visible in history; DPR 1 and 2 screenshots and a rotated photo map correctly.

### F06 — Reliability, history and export (P0 release gate)

- **Feature:** history view, export/clear, storage usage, diagnostics export.
- **Behavior:** crash injection at every write boundary, corrupt input, schema mismatch, unpair with pending work, outbox limits.
- **Experience:** actionable errors, no lost committed snapshot, recoverable drafts.
- **Acceptance:** full [failures.md](failures.md) matrix; 50 complete loops with network interruptions and restarts; soak with 100+ snapshots; zero lost or duplicated snapshots.

### F07 — Visual tools and precision (dropped)

Dropped 2026-12-23 after device testing: shape, measure, text and frame tools added friction over plain ink. The canvas is ink only; storyboards keep their preset frames. `get_sketch` still describes shapes and frames found in older canvases. Original scope, for reference:

- **Feature:** rectangles, arrows, lines, measurement tool with explicit units, multiple frames, selection groups.
- **Behavior:** stable object IDs, z-order, exact dimensions exported in `get_sketch` text.
- **Experience:** quick shapes and rulers without Figma complexity.
- **Acceptance:** three layout variants on one canvas, Done on one frame only; agent receives exact typed sizes and relative positions.

### F08 — Browser capture helper and DOM anchors (P1)

- **Feature:** Playwright helper script/skill the agent runs to capture a page with viewport, DPR, scroll, git commit and dirty state, plus visible element boxes.
- **Behavior:** annotations mapped to candidate elements by overlap; stale capture flagged; no hidden or password fields captured.
- **Experience:** agent knows which component the user circled.
- **Acceptance:** DPR 1/2 and scrolled pages map anchors to the right element; nested/ambiguous cases are reported as ambiguous.

### F09 — Mac menu bar send / capture (P1)

- **Feature:** send a file or captured window to the iPad from the menu bar.
- **Behavior:** ScreenCaptureKit picker, permission requested only on use, import fallback when denied.
- **Experience:** menu bar shortcut, thumbnail confirmation.
- **Acceptance:** chosen window arrives on iPad; denial falls back to file import; no other window content captured.

### F10 — Multi-project routing (P1)

- **Feature:** optional project tag on canvases; `get_sketch(project)` filter; MCP server launched with `--project` per repo.
- **Behavior:** untagged sketches still visible to all; tag mismatch never silently returns another project's sketch.
- **Experience:** project picker in the Done bar.
- **Acceptance:** two agents in two repos each receive only their own project's sketches.

### F11 — Motion storyboard (P2)

- **Feature:** ordered frames with durations/easing.
- **Behavior:** contact sheet + timing JSON returned by `get_sketch`.
- **Experience:** draw the states of an interaction; typed note describes it.
- **Acceptance:** four-state dropdown storyboard implemented correctly by the agent.
- Voice notes were dropped by product decision (2026-12-23); typed notes cover it.

## Removed from v1.0

Harness adapters (Codex app-server, Claude SDK), dispatch queue and uncertain-delivery handling, auto-submit and remote mode. (Live canvas sync came back in v2 as pull-only streaming, ADR-08.) The pull-only MCP model makes them unnecessary.

## Issue template

Each slice issue and PR covers: user problem; feature scope and exclusions; behavior (states, permissions, edge cases, recovery); experience (flow, copy, accessibility, latency); technical contract (modules, messages, schema, security); acceptance scenarios with device evidence; definition of done (runs end-to-end, tests, docs updated).
