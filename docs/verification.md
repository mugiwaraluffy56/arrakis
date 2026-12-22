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

Measure with signposts and Instruments on real hardware (see the test devices below); record deviations.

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

## Device run — 2026-12-23

Hardware: iPad Air 11-inch (M3), iPadOS 27.1, Apple Pencil; MacBook Pro (notched display), macOS 26.6.2. Free Personal Team signing. Agents: Claude Code 2.1.353, Codex CLI 0.179.0, both registered against the installed `arrakis-mcp`.

| Check | Result |
|---|---|
| Install + launch signed iPad app (`scripts/install-ipad.sh`) | Pass (after trusting the developer profile) |
| Pairing by QR, Bonjour discovery, `status.json` shows `ipadConnected` | Pass |
| Agent → iPad: Claude Code `send_to_ipad` queued while unpaired; delivered after pairing, acked, moved to `sent/` | Pass |
| Inbox image opens as review canvas, Pencil ink, Done → preview → Send → "On Mac" | Pass after fix `f746cff` (viewport fit ran before layout; canvas opened at 135 pt) |
| Claude Code `get_sketch`: described the base image and the red loop's position | Pass |
| Codex `get_sketch`: same description | Pass |
| Read receipt relayed, iPad shows "Seen by agent" | Pass |
| Rotation with an open canvas keeps ink aligned | Pass |
| Wi-Fi off → "Saved on iPad"; Wi-Fi on → "On Mac" within seconds | Pass |

| Live canvas: strokes reach `live/` within seconds with no Done; Claude Code `get_sketch` reports "LIVE canvas" | Pass (`8a0c02a`) |
| Agent image opens on screen by itself on arrival | Pass |
| F09: Mac window "Send window…" → delivered and opened on the iPad | Pass |
| F11: storyboard drawn live; Codex `get_sketch` reports live storyboard, 3 steps, which steps have ink | Pass |
| F10: Done with Project "arrakis"; agent with `--project arrakis` lists it, agent with `--project other` does not (untagged sketches visible to both, by design) | Pass |
| F08: Playwright full-page capture → iPad → ink circle on Save → `get_sketch` names `[data-testid="save"]` "Save", not Cancel | Pass |

Found on device and fixed: canvas paper hidden under PencilKit's opaque background and fit-to-view drifting down to 0.1 zoom (`a7a3351`); shape/measure/text/frame tools removed by product decision. Earlier: menu bar item hidden behind the notch (added an Arrakis window with the same controls, `f746cff`); ad-hoc signing re-prompted for Keychain access on every rebuild (`install.sh` now signs with the Apple Development identity).

All shipped slices exercised on device; F07 was dropped. Known gaps: the iPad learns new project tags only on reconnect, and the iPad reconnects 4–5 s after a Mac host restart (was ~50 s; retry cap lowered to 4 s in the foreground). Performance has not been measured on hardware.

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
