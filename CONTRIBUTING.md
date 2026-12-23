# Contributing to Arrakis

Thanks for helping. Arrakis is small on purpose: one person, one iPad, one Mac, a local network, and whatever MCP agent they already use. Changes that keep it that way are the easiest to merge. Before starting something big, open an issue so we can agree on the shape first.

## Set up

You need a Mac with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). An iPad is only needed for changes to the iPad app.

```bash
git clone https://github.com/mugiwaraluffy56/arrakis
cd arrakis
swift test                 # core, wire protocol, TLS link and MCP tool tests
xcodegen generate          # Arrakis.xcodeproj is generated, never committed
open Arrakis.xcodeproj
```

To try your build end to end, `scripts/install.sh --claude --codex` installs the Mac app and MCP server, and `scripts/install-ipad.sh YOUR_TEAM_ID` puts the app on a plugged-in iPad. `scripts/uninstall.sh` reverses the Mac side.

## Where things live

| Path | What |
|---|---|
| `Sources/ArrakisCore` | Models, storage, marks, sketch rendering, Keychain |
| `Sources/ArrakisProtocol`, `ArrakisTransport` | Wire messages and the TLS-PSK link |
| `Sources/ArrakisHost`, `ArrakisClient` | Mac and iPad sides of the sync |
| `Sources/ArrakisMCP`, `mcp/` | The MCP tools and the `arrakis-mcp` executable |
| `apps/` | SwiftUI iPad app and Mac menu bar app |
| `integrations/playwright` | Screenshot capture helper for `send_to_ipad` |
| `docs/` | Design docs: protocol, storage, MCP tools, decisions |
| `web/` | The website, deployed to GitHub Pages on push |

## Making a change

- Keep the docs in `docs/` in sync with the code. Tool names, message names, paths and limits there are contracts, not prose.
- Add or update a test for behavior you change. MCP tool output, wire messages and storage formats all have tests under `Tests/`.
- Handle every error path. Arrakis must never lose a sketch or silently drop a failure; see [docs/failures.md](docs/failures.md).
- Arrakis never starts, wakes or steers an agent. Agents pull; the user's prompt is the only trigger. Changes that push work at an agent will not be merged.
- No network calls beyond the local iPad ↔ Mac link.

## Commits and pull requests

- One-line commit messages in the imperative mood, under 72 characters: `fix crop when the canvas is empty`.
- Sign off every commit for the [Developer Certificate of Origin](https://developercertificate.org): `git commit -s`.
- CI runs `swift test` and builds both apps on every pull request. Please make sure both pass locally first.

By contributing you agree your work is released under the [MIT License](LICENSE).
