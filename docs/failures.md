# Failure behavior (mandatory)

| Failure | User sees | System does |
|---|---|---|
| Mac absent at launch | Canvas opens, offline indicator | Local files open with no network |
| Wi-Fi drops while drawing | No lost ink, indicator changes | Canvas unaffected; reconnect with backoff |
| Done while offline | "Saved on iPad. Will send when the Mac reconnects." | Snapshot stays in `pending/`, sent on reconnect |
| Transfer interrupted | Sending progress persists | Resume from verified offset or restart file; incomplete snapshot never visible to MCP |
| ACK lost, iPad resends | One snapshot | Same ID + hash returns stored ACK |
| Mac crashes after write, before ACK | Pending until reconnect | `hello` reveals snapshot already present; ACK sent |
| Agent calls `get_sketch` with nothing new | Agent says no new sketch | Tool returns latest with "already read" flag |
| Agent sends image while iPad offline | Inbox fills on next connect | Image waits in `outbox/` |
| Agent sends a bad file | Agent gets a clear tool error | Rejected before copy; nothing reaches the iPad |
| Host not running when agent calls tools | `get_sketch` still works; `send_to_ipad` says "queued, Mac app not running" | MCP reads/writes the directory directly |
| iPad backgrounded or locked | Work saved | Save on background; reconnect and sync on foreground |
| Mac sleeps | Disconnected indicator, drawing continues | Re-advertise on wake; iPad reconnects |
| Local network permission denied | Explanation + Settings path | Manual `host:port` fallback |
| Large image or disk full | Actionable error | Reject before decode; no ACK for failed writes |
| Corrupt file | Clear error | SHA-256 mismatch → discard and re-request |
| Protocol or schema mismatch | Upgrade message | Fail closed; local drafts untouched |
| Unpaired | Re-pair screen, drafts kept | Handshake fails; pending snapshots wait |
| Duplicate image from agent | One inbox item | Dedupe by `imageId` |
| Incoming image while sketching | Badge only | Current canvas untouched; new canvas created only when opened |
| Client can't show MCP images | Agent gets a file path instead | Documented per client in mcp.md |
