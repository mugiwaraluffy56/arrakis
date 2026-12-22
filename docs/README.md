# Arrakis

Bidirectional visual prompting between an iPad and coding agents on a Mac.

Native iPad + macOS product specification, architecture and FBX delivery plan.

**Status:** implementation-ready design, not yet built or benchmarked
**Target:** iPad Air M3 with Apple Pencil, MacBook Pro M4
**Product name:** Arrakis
**Version:** 2.0 · 22 December 2026 (v1.0 superseded: harness adapters replaced by pull-only MCP)

## Executive decision

Build a native SwiftUI iPadOS app, a native macOS menu bar host, and a small MCP stdio server. The user keeps prompting their existing coding agent (Codex, Claude Code or any MCP client) on the Mac. The agent reaches the iPad only through MCP tool calls: it reads the sketch the user committed, or pushes an image to the iPad for the user to draw on.

The cycle is:

1. User draws on the iPad and taps **Done**. The snapshot goes to the Mac.
2. User prompts the agent normally ("implement my sketch", "check it out").
3. Agent calls `get_sketch` and receives the annotated image plus any typed note.
4. Agent works, then may call `send_to_ipad` with a screenshot. The tool returns immediately and the agent ends its reply.
5. User annotates the screenshot on the iPad, taps **Done**, prompts "check it out", and the loop repeats.

The app never starts, wakes, steers or waits on an agent. The user's own prompt is the only trigger. This removes harness adapters, dispatch queues, delivery leases and ambiguous-delivery handling from the product entirely.

Design for one trusted user, one paired iPad and one Mac. Not a collaborative whiteboard.

### Non-goals

- Figma replacement, web/PWA canvas, video/screen mirroring, cloud backend, accounts, cross-platform support.
- Starting, waking, steering or blocking an agent turn. No harness-specific adapters, no keystroke injection, no reading harness databases, no provider credential handling.
- Sending every stroke to a model. Only a snapshot the user committed with **Done** is readable by default.
- Automatic conversion of freehand lines into exact HTML/CSS.
- Remote/internet access. LAN only.

## Documents

| File | Contents |
|---|---|
| [decisions.md](decisions.md) | Architecture decision log (ADRs) |
| [product.md](product.md) | Workflows, information architecture, UI contract |
| [architecture.md](architecture.md) | Topology, modules, repository layout, install and lifecycle |
| [canvas-and-storage.md](canvas-and-storage.md) | Canvas document model, snapshot package, on-disk storage, authority |
| [transport.md](transport.md) | Pairing and iPad ↔ Mac wire protocol |
| [mcp.md](mcp.md) | MCP server, tools, client setup |
| [security.md](security.md) | Threat model and privacy |
| [failures.md](failures.md) | Mandatory failure behavior |
| [slices.md](slices.md) | FBX vertical slices (tracked as GitHub issues) |
| [verification.md](verification.md) | Test strategy, performance targets, release gates, build plan, references |

## Validation note

Proposed types, message names, tool names, targets and paths are application contracts to implement and test, not claims about Apple or harness APIs. The first slice (F00) is a real-device compatibility spike: MCP image results in each client, PencilKit rendering and local TLS must be proven before the rest is built.
