# Security and privacy

Screenshots may contain private UI, internal data and secrets. Treat the LAN as hostile and agent-provided content as untrusted.

| Threat | Control |
|---|---|
| Rogue device on the LAN / Bonjour spoof | TLS-PSK: without the QR-delivered key no handshake completes in either direction |
| Leaked QR | QR shown only on demand, auto-hides after 2 min; Unpair rotates the key |
| LAN eavesdropping | TLS for all traffic (TLS 1.2 PSK suite `TLS_PSK_WITH_AES_128_GCM_SHA256`, AES-GCM); no plaintext listener |
| Other local processes reading data | Storage directory 0700 under the user's home; same-user compromise is out of scope |
| `send_to_ipad` used to exfiltrate files | Only PNG/JPEG by magic bytes, size and pixel caps, symlink checks; image is shown to the user, not forwarded anywhere |
| Agent reading another project's sketches | A server started with `--project` rejects any other `project` argument |
| Concurrent writers (host + several MCP processes) | Atomic rename publishes; crash leftovers are cleaned only when older than 10 minutes |
| Malicious images / decoder bugs | Byte and decoded-pixel caps before decode; no SVG, no remote URLs |
| Prompt injection via text in images or notes | `get_sketch` labels image text as reference material; the agent's own sandbox and approval policy remain in force |
| Path traversal | Snapshot/image IDs are UUIDs validated before any path join; no caller-supplied paths inside storage |
| Unbounded disk or queue | Size caps, outbox limit (100 pending), clear error when exceeded |
| Data left behind | App-private directories, Keychain for keys, explicit export/clear; no promise of secure SSD erase |

## Privacy

- No analytics, no crash upload, no network access beyond the paired LAN peer.
- Images reach a model provider only when the user's own agent calls `get_sketch`; the agent's provider terms apply. The first-run screen states this.
- The app stores no provider credentials and never touches harness login.
- Logs contain IDs, sizes and error codes only.
