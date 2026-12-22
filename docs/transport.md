# Transport: pairing and wire protocol

Implemented in `Sources/ArrakisProtocol` (framing, messages, pairing payload) and `Sources/ArrakisTransport` (Network.framework).

## Pairing

1. On first launch the Mac app generates a host ID (UUID) and a random 32-byte pre-shared key and stores both in the Keychain (`dev.arrakis.host`).
2. **Pair iPad…** in the menu bar shows a QR code for `arrakis-pair:<base64 JSON>` where the JSON is `{v, hostId, psk, name, host, port}`: Bonjour instance name plus the Mac's current IPv4 and port as a fallback. The QR hides after 2 minutes. **Copy code** puts the same text on the clipboard for manual entry.
3. The iPad scans it (VisionKit, camera only while the sheet is open) or accepts the pasted text, validates it, and stores it in its Keychain (`dev.arrakis.pad`).
4. Connections use TLS with the pre-shared key (`sec_protocol_options_add_pre_shared_key`). Network.framework exposes PSK through TLS 1.2 PSK cipher suites; the suite is pinned to `TLS_PSK_WITH_AES_128_GCM_SHA256`. A peer without the key cannot complete the handshake in either direction (tested: `wrongKeyNeverConnects`).
5. Bonjour advertises `_arrakis._tcp` with only `hostId` and the wire version in the TXT record.
6. **Unpair…** on the Mac rotates the key and host ID, restarts the listener and drops the connection; the iPad must scan a new code. **Forget this Mac** on the iPad deletes its copy.
7. The iPad tries Bonjour first and falls back to the `host:port` from the code. No cloud relay, no port forwarding. The Mac listens on port 52790 when free, else any port (the QR always carries the bound port).

Info.plist keys: `NSLocalNetworkUsageDescription`, `NSBonjourServices` (both apps), `NSCameraUsageDescription` (iPad).

## Framing

- Frame = 4-byte big-endian length (of kind + payload) + 1-byte kind + payload.
- Kind `0x01` control: UTF-8 JSON envelope, max 256 KiB.
- Kind `0x02` chunk: 32-byte raw SHA-256 of the file + 8-byte big-endian offset + 8-byte big-endian total size + up to 256 KiB of data.
- The decoder checks the length against the per-kind limit before buffering, rejects unknown kinds and empty frames, and handles frames split across or merged within reads.
- Files over 25 MiB or 16 MP are rejected before decode.

## Control envelope

```json
{ "v": 1, "type": "snapshot.offer", "id": "msg-uuid", "payload": { … } }
```

Dates are ISO 8601 UTC with exactly three fractional digits (`2026-12-22T18:00:00.250Z`), derived from integer milliseconds so manifests re-encode byte-identically.

## Messages

| Type | Direction | Payload |
|---|---|---|
| `hello` | iPad → Mac | `protocolVersion`, `deviceName`, `readsSince` (newest read receipt the iPad has) |
| `hello.ok` | Mac → iPad | `protocolVersion`, `hostName`, `projects` |
| `snapshot.offer` | iPad → Mac | `manifest`, `files[{name, sha256, size}]`, `live` (true: in-progress canvas, stored in `live/`, newest wins, at most one in flight) |
| `snapshot.need` | Mac → iPad | `snapshotId`, `files[{sha256, offset}]` still missing |
| `snapshot.ack` | Mac → iPad | `snapshotId`, `receivedAt`; sent only after the snapshot directory was renamed into place |
| `snapshot.read` | Mac → iPad | `snapshotId`, `readAt` (an agent called `get_sketch`) |
| `image.available` | Mac → iPad | outbox `manifest` |
| `image.fetch` | iPad → Mac | `imageId`, `offset` |
| `image.ack` | iPad → Mac | `imageId`; the Mac moves the image from `outbox/` to `sent/` |
| `agent.layer` | Mac → iPad | `AgentLayer` (`layerId`, `canvasId`, `message`, `marks`); newest per canvas, resent after every reconnect, the iPad ignores a `layerId` it already has (so a user's clear sticks) |
| `ping` / `pong` | either | liveness; the iPad pings every 15 s, the Mac drops a connection silent for 45 s |
| `error` | either | `code`, `message`, `retryable`, `correlationId` |

The first control message must be `hello` within 10 s; a different wire version is rejected and the connection closed.

## Delivery rules

- On connect the iPad offers every pending snapshot (oldest first, one at a time) and resumes unfinished downloads.
- The Mac announces every outbox image not yet acknowledged; the iPad downloads new images immediately (prefetch) so the inbox opens instantly.
- Both sides dedupe by ID. A re-offered snapshot with the same ID and identical manifest gets an ACK; a different manifest under the same ID is rejected as `conflict` and the iPad keeps it pending without retrying.
- Partial files live in `incoming/<sha256>.part` (Mac) and `inbox-parts/` (iPad). A reconnect resumes at the received offset; a hash mismatch deletes the partial and restarts from 0.
- Reconnect backoff 0.5 s → 30 s with jitter while in the foreground; immediate on network path change, new snapshot, or app foregrounding.
- Senders await each chunk, so control messages interleave with bulk transfer.
