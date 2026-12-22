# Verification, performance and build plan

## Tests

- **Unit:** coordinate transforms round-trip, composite crop math, framing with split/merged reads, size bounds, manifest hashing, dedupe by ID + hash, atomic store recovery, MCP input validation (paths, magic bytes, caps).
- **Integration:** Mac host + simulated iPad client over TLS-PSK on loopback; interrupted transfers; lost ACKs; wrong key rejected; MCP server driven by a test MCP client asserting exact image bytes in `get_sketch` results.
- **UI:** XCUITest for offline launch, canvas state, Done flow, inbox, history, rotation, Dynamic Type. Pencil pressure, palm rejection and latency need manual tests on the physical iPad.
- **E2E:** small demo web app; sketch → agent implements → screenshot → annotate → agent fixes → screenshot; verify only intended UI changed. Run with both Codex and Claude Code.

## Performance targets (to measure, not claims)

| Metric | Target |
|---|---|
| Pencil rendering | native refresh rate; no network or disk work on main thread |
| Local autosave | p95 < 300ms after stroke-end debounce |
| Done → On Mac | p95 < 2s for ≤ 2 MiB snapshot on healthy LAN |
| Agent image → iPad inbox | p95 < 2s for metadata, full image on open |
| Reconnect | p95 < 5s after network returns (foreground) |
| iPad memory | < 250 MiB in a typical review session |
| Integrity | zero ACKed snapshots lost in fault tests |
| Model usage | zero; only the user's agent calls cost tokens |

Measure with signposts and Instruments on the actual M4 Mac and iPad Air M3; record deviations.

## Per-PR gates

swift-format, warnings as errors where practical, strict concurrency, unit/integration tests, wire fixtures for protocol changes, device evidence for canvas/network changes, accessibility check, no secrets or images in logs. Xcode builds run on the Mac; simulator CI complements but never replaces device tests.

## Release acceptance

1. Fresh Xcode install on both devices, pair, work with no cloud service.
2. Sketch and review canvases both work offline and sync on reconnect.
3. Codex and Claude Code each read a sketch and send a screenshot back.
4. 50 loops with interruptions: no lost or duplicated snapshots.
5. Permission denial and disconnects tested.
6. Export and clear work; data survives signing refresh.
7. No open critical security issue.
8. Benchmarks recorded against targets.
9. README build steps tested on the owner's Mac.

## Build plan

- **Stage 0:** F00 spike.
- **Stage 1:** F01–F03 local core.
- **Stage 2:** F04–F05 full loop (private alpha).
- **Stage 3:** F06 reliability (personal release gate).
- **Stage 4:** F07–F10 as daily use demands.
- **Stage 5:** F11 if justified.

## Agent implementation brief

> Implement only the current slice. Read docs/ and inspect existing code first. Native Apple UX, local-first, pull-only MCP. Smallest complete vertical change with behavior, validation, persistence, failure states, tests and docs. Do not add a web frontend, start or wake agents, or claim untested capability. Verify on device when the slice touches canvas or network. Summarize changed files, tests run, limitations and next slice. If an Apple API or MCP behavior differs from these docs, check official docs and the installed version, update decisions.md, and use the supported alternative.

## References

- PencilKit: https://developer.apple.com/documentation/pencilkit/pkcanvasview, https://developer.apple.com/documentation/pencilkit/pkdrawing-swift.struct
- Network framework: https://developer.apple.com/documentation/network
- Local network privacy: https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy
- ScreenCaptureKit: https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos
- MCP specification: https://modelcontextprotocol.io/specification
- MCP Swift SDK: https://github.com/modelcontextprotocol/swift-sdk
- Claude Code MCP: https://code.claude.com/docs/en/mcp
- Codex MCP config: https://github.com/openai/codex/blob/main/docs/config.md
- Apple developer memberships: https://developer.apple.com/support/compare-memberships/
