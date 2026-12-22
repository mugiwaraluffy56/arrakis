# Arrakis design docs

How Arrakis is built: product contract, architecture, wire protocol, MCP tools and the decisions behind them. For installing and using it, see the [main README](../README.md).

## In one paragraph

A native SwiftUI iPad app, a macOS menu bar host and a small MCP stdio server. You keep prompting your existing coding agent (Claude Code, Codex or any MCP client) on the Mac. The iPad canvas streams to the Mac while you draw; the agent reads it with `get_sketch` (smart crops, marks numbered in drawing order, only-new views), can wait for you with `wait_for_changes`, sends screenshots to the iPad with `send_to_ipad`, and points at things on your canvas with `draw_on_canvas`. Arrakis never starts, wakes or steers an agent: your own prompt is the only trigger. **Done** saves a durable, receipted version.

Designed for one trusted user, one paired iPad and one Mac, on a local network. Not a collaborative whiteboard.

### Non-goals

- Figma replacement, web canvas, screen mirroring, cloud backend, accounts, cross-platform support.
- Starting, waking, steering or blocking an agent turn. No harness-specific adapters, no keystroke injection, no reading agent databases, no provider credential handling.
- Automatic conversion of freehand lines into exact HTML/CSS.
- Remote or internet access. LAN only.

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

Types, message names, tool names and paths in these docs are the app's own contracts, kept in sync with the code and its tests.
