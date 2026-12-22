# Architecture decisions

| ID | Decision | Rationale |
|---|---|---|
| ADR-01 | Native SwiftUI with a UIKit PencilKit bridge on iPad; SwiftUI/AppKit menu bar app on Mac | Native pencil input and gestures; no browser surface |
| ADR-02 | Mac host runs inside the menu bar process | One install, one lifecycle; keeps running when its window closes |
| ADR-03 | Bonjour discovery + TLS with a pre-shared key delivered by QR code (TLS 1.2 PSK suite `TLS_PSK_WITH_AES_128_GCM_SHA256`, the PSK mode Network.framework exposes) | Encrypted and mutually authenticated with no certificate or PAKE machinery; discovery is never treated as identity |
| ADR-04 | Network.framework TLS over TCP with length-prefixed framing | Simple native duplex transport; no HTTP or WebSocket server |
| ADR-05 | Swift 6 strict concurrency, actor-owned services | Deterministic mutation ordering; no I/O on the main thread |
| ADR-06 | Plain files with atomic writes as storage on both devices; no database in V1 | Data is a list of immutable snapshots; directory listing is the index. Revisit if listing or querying becomes slow |
| ADR-07 | Single human writer per canvas; agent-sent images are immutable base layers | No CRDT/OT needed |
| ADR-08 | **Live canvas**: the open canvas streams to the Mac while the user draws; **Done** saves a durable, receipted version | The agent sees what is on the iPad when it calls `get_sketch`, no Done needed (decided 2026-12-23 after device testing). Still pull-only: no model call per stroke, nothing wakes the agent. Live frames are newest-wins and memory-only on the iPad; only Done enters history |
| ADR-09 | Pull-only MCP stdio server is the sole agent integration | Works identically in Codex, Claude Code and any MCP client that supports image results; the user's prompt is the trigger |
| ADR-10 | MCP server and Mac host share a storage directory instead of an IPC protocol | Host is the only writer of `snapshots/`, MCP server the only writer of `outbox/`; no socket protocol to version |
| ADR-11 | At-least-once delivery with idempotent, content-hashed commits | Network retries are safe; duplicates collapse by snapshot ID |
| ADR-12 | Original image + separate ink layer; model receives a rendered composite | Non-destructive editing and clean visual grounding |
| ADR-13 | Finite frames in a pan/zoom workspace | Reliable coordinates, bounded memory |
| ADR-14 | MCP server and Mac host written in Swift, using the official MCP Swift SDK (pinned 1.0.0) | One language and toolchain across the project |
| ADR-15 | Product name Arrakis: bundle IDs `dev.arrakis.*`, Bonjour `_arrakis._tcp`, binary `arrakis-mcp` | Decided 2026-12-23 |

## Superseded

| Old ID (v1.0) | Was | Replaced by |
|---|---|---|
| ADR-06 | SQLite via GRDB + content-addressed store | ADR-06 plain files |
| ADR-08 (v2.0) | Done is the only commit point, no live draft sync | ADR-08 live canvas + Done |
| ADR-09 / ADR-10 | Per-harness MCP bridge over Unix socket + Codex app-server adapter, Claude adapter later | ADR-09 pull-only MCP, ADR-10 shared directory |
| ADR-11 | Durable agent dispatch with uncertain-delivery reconciliation | Removed; the app never dispatches to an agent |
| ADR-14 | Local approval of model submission | Removed; the user's own prompt to their agent is the approval |
| ADR-03 | Pinned certificate + device keypair enrollment | ADR-03 TLS-PSK via QR |

## Alternatives kept open

- A TLS WebSocket transport is acceptable if a maintained native implementation is chosen. Keep internal boundaries transport-independent.
- Push notification into an idle agent (e.g. client-specific channel features) may be added later as an optional extra. The pull flow must remain complete without it.
- Move to SQLite if snapshot counts make directory scans measurably slow.
