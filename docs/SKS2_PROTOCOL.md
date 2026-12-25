# SonoKeep Open Sync Protocol Specification (`SKS2`, Version 2)

This specification defines `SKS2` version `2`, the local-network synchronization protocol implemented by SonoKeep. External developers can implement compatible Linux, NAS, or Android peers against this specification without reverse-engineering proprietary blobs or using any cloud relay.

All constants, wire headers, cryptographic inputs, Bonjour identifiers, and JSON field names below match the reference implementation in `Sources/SonoKeepSync/`, `Sources/SonoKeepCore/Sync/`, `Sources/SonoKeepCore/Models/MobileExperienceModels.swift`, and `Sources/SonoKeepIntegrations/Sync/MacCompanionSyncServer.swift`.

---

## 1. Architecture Overview

- **Local-only transport**: Discovery, pairing, delta sync, artwork transfer, and audio transfer run directly over LAN Wi-Fi, Ethernet, or peer-to-peer Wi-Fi (AWDL). No cloud account, external server, or CA certificate is required.
- **Server / Client roles**: The library host (for example, SonoKeep on macOS or a NAS daemon) advertises over Bonjour/mDNS and listens for authenticated TLS 1.2 PSK connections. The companion client (for example, iPhone, iPad, or Android) discovers the host, connects, negotiates sync scope, pulls incremental `change_log` deltas, pushes idempotent listening/rating/playlist/tag mutations, and pulls missing artwork and audio chunks.
- **Per-peer 256-bit keys**: A single-use 6-digit code authenticates a temporary isolated pairing listener, then X25519 key agreement and HKDF-SHA256 derive a fresh 256-bit persistent pre-shared key (`peerPSK`) unique to `(serverPeerID, clientPeerID)`.
- **Zero silent data loss**: Play counts merge via idempotent delta batches (`batchID`), ratings and loved flags merge via monotonic Last-Write-Wins timestamps, playlists merge per entry with tombstones, and tracks are never deleted without explicit user consent.

---

## 2. Service Discovery (Bonjour / mDNS)

A host advertises up to two mDNS/DNS-SD TCP services in domain `local.`:

| Service Type | Constant | Purpose |
| --- | --- | --- |
| `_sonokeep-sync._tcp` | `SyncWireConstants.bonjourServiceType` | Persistent authenticated sync listener accepting paired peers. |
| `_sonokeep-pair._tcp` | `SyncWireConstants.bonjourPairingServiceType` | Temporary isolated pairing listener advertised only while a single-use 6-digit pairing window is open. |

Apple peers enable `NWParameters.includePeerToPeer = true` on both listeners and browsers so direct peer-to-peer Wi-Fi works alongside standard LAN mDNS. Non-Apple peers (Linux Avahi, NAS, Android NSD) advertise and browse `_sonokeep-sync._tcp` and `_sonokeep-pair._tcp` over standard mDNS on LAN.

### 2.1 TXT Record Keys on `_sonokeep-sync._tcp`

| Key | Value Format | Required | Notes |
| --- | --- | --- | --- |
| `ver` | `"2"` | Yes | Decimal `SyncWireConstants.protocolVersion`. |
| `id` | UUID string | Yes | Stable host `serverPeerID`. |
| `name` | UTF-8 string | Yes | Human-readable display name, truncated to at most 63 characters. |
| `pair` | `"1"` or `"0"` | Yes | `"1"` when a single-use 6-digit pairing window is currently active, `"0"` otherwise. |
| `pairPort` | Decimal `UInt16` | Conditional | Included only when `pair=1` and `pairingPort > 0`. TCP port of the temporary pairing listener. |
| `caps` | `"tcp-pool,quic,aac256"` | Yes | Comma-separated transport and transcode capability tokens. |

---

## 3. Transport Security

### 3.1 Authenticated TCP + TLS 1.2 PSK

All pairing and sync connections over TCP use TLS 1.2 strictly pinned (`min = TLS 1.2`, `max = TLS 1.2`) with Pre-Shared Key (RFC 4279 / RFC 5487) authentication and AEAD AES-GCM cipher suites:

| Preference | Cipher Suite | IANA Code |
| --- | --- | --- |
| 1 | `TLS_PSK_WITH_AES_256_GCM_SHA384` | `0x00A9` |
| 2 | `TLS_PSK_WITH_AES_128_GCM_SHA256` | `0x00A8` |

Recommended TCP socket options (matching `SyncTLSConfiguration.makeServerTCPParameters`):
- `TCP_NODELAY = true`
- Keepalive enabled: idle `15` s, interval `5` s, count `3`

PSK identities and keys:
- **During pairing** (on `_sonokeep-pair._tcp` / `pairPort`):
  - PSK Identity: UTF-8 `"sonokeep-pair-v2"`
  - PSK: 32-byte `ephemeralPSK` derived from the 6-digit code (Section 4.1)
- **After pairing** (on `_sonokeep-sync._tcp`):
  - Client PSK Identity: UTF-8 `<clientPeerID>`
  - PSK: 32-byte persistent `peerPSK` derived during pairing (Section 4.3)
  - Server registers all paired peers' `(identity: clientPeerID, psk: peerPSK)` credentials on its TLS-PSK context and reloads the listener whenever a peer pairs or unpairs. Before the first peer pairs, the reference server binds a random 32-byte placeholder credential under identity `"__sonokeep-unpaired__"` so unknown clients fail the TLS handshake cleanly.

On Apple platforms, `SyncKeychainStore` persists each raw 32-byte `peerPSK` in Keychain under service `"audio.sonokeep.sync.psk"`, account `<remotePeerID>`, with accessibility `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Linux/NAS/Android implementations should store per-peer 32-byte keys with equivalent OS secret storage or `0600` file permissions.

### 3.2 Optional QUIC Transport

An experimental QUIC transport is defined with:
- ALPN: `"sonokeep-sync-v2"` (`SyncWireConstants.quicALPN`)
- Flow control parameters: `idleTimeout = 30000` ms, `initialMaxData = 16 MiB`, `initialMaxStreamDataBidirectionalLocal = 4 MiB`, `initialMaxStreamDataBidirectionalRemote = 4 MiB`, `initialMaxStreamsBidirectional = 64`
- Because RFC 9001 mandates TLS 1.3 inside QUIC, `SyncTLSConfiguration.computeMutualAuthTag` defines an application-layer mutual HMAC tag derived from `peerPSK`:

```text
quicAuthTag = HMAC-SHA256(
    key  = peerPSK,
    data = UTF8("sonokeep-quic-auth-v2|") || UTF8(peerID) || 0x7C || nonce
)
```

Production sync sessions currently default to the multi-stream TLS 1.2 PSK TCP pool (`tcp-pool`), which is the mandatory transport for third-party interoperability.

---

## 4. Pairing Handshake (Single-Use 6-Digit Code to Persistent 256-Bit PSK)

The host opens a single-use pairing session with:
- `code`: 6 cryptographically random ASCII digits (`000000` through `999999`)
- `ttlSeconds`: `180` seconds (`SyncPairingManager.defaultTTLSeconds`)
- `maxAttempts`: `5` failed proof attempts (`SyncPairingManager.maxAttempts`), after which the session locks out permanently. A pairing connection whose TLS handshake fails counts as an attempt, because a wrong code derives the wrong pairing PSK and never gets as far as `pairInit`
- `isConsumed`: flipped to `true` immediately on the first valid `pairInit`, invalidating the code and closing the pairing listener

### 4.1 Ephemeral Pairing PSK Derivation

Both peers derive a 32-byte `ephemeralPSK` from the trimmed 6-digit code using HKDF-SHA256 (RFC 5869):

```text
ephemeralPSK = HKDF-SHA256(
    ikm    = UTF8(code),
    salt   = UTF8("sonokeep-pair-v2-salt"),
    info   = UTF8("sonokeep-pair-v2"),
    length = 32
)
```

The client connects to the host's isolated pairing listener (`_sonokeep-pair._tcp` or `pairPort`) using TLS 1.2 PSK with identity `"sonokeep-pair-v2"` and key `ephemeralPSK`.

### 4.2 Client Sends `pairInit` (`0x01`)

The client generates:
- An ephemeral X25519 keypair (`clientPriv`, `clientPub` = 32 raw bytes)
- A 32-byte random `clientNonce`
- A 32-byte `codeProof`:

```text
codeProof = HMAC-SHA256(
    key  = ephemeralPSK,
    data = UTF8(clientPeerID) || 0x7C || clientEphemeralPublicKey || clientNonce
)
```

Note the single ASCII pipe byte `0x7C` (`|`) between `UTF8(clientPeerID)` and the raw 32-byte `clientEphemeralPublicKey`, with no separator between `clientEphemeralPublicKey` and `clientNonce`.

The client sends a JSON `pairInit` (`0x01`) frame:

```json
{
  "clientPeerID": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
  "clientDisplayName": "Pixel 9",
  "clientDeviceModel": "Pixel9",
  "clientEphemeralPublicKey": "<base64-32-bytes>",
  "clientNonce": "<base64-32-bytes>",
  "codeProof": "<base64-32-bytes>"
}
```

### 4.3 Server Verification, X25519 Agreement, and `pairComplete` (`0x02`)

On receiving `pairInit`:
1. Validate `clientNonce.count == 32` and `clientEphemeralPublicKey` is a valid 32-byte X25519 public key.
2. Verify active pairing session is present, not consumed (`pairingAlreadyUsed`), not expired (`pairingExpired`), and `failedAttempts < 5` (`pairingLockedOut`).
3. Recompute `expectedProof` and compare with `codeProof` in constant time. On mismatch, increment `failedAttempts`, return `error` (`0x7F`) with `pairingInvalidCode` (or `pairingLockedOut` on the 5th failure), and close the connection.
4. Mark the session `isConsumed = true` immediately.
5. Generate an ephemeral X25519 keypair (`serverPriv`, `serverPub` = 32 raw bytes) and a 32-byte random `serverNonce`.
6. Compute X25519 shared secret `sharedSecret = X25519(serverPriv, clientPub)` (32 bytes) and derive the persistent 32-byte `peerPSK`:

```text
salt = SHA256(clientNonce || serverNonce)
info = UTF8("sonokeep-peer-psk-v2|" + serverPeerID + "|" + clientPeerID)

peerPSK = HKDF-SHA256(
    ikm    = sharedSecret,
    salt   = salt,
    info   = info,
    length = 32
)
```

7. Save `(clientPeerID, peerPSK)` to persistent secret storage and reload the authenticated `_sonokeep-sync._tcp` TLS-PSK listener BEFORE sending `pairComplete`, so the client can reconnect immediately on `syncPort`.
8. Compute the 32-byte server confirmation MAC:

```text
serverProof = HMAC-SHA256(
    key  = peerPSK,
    data = UTF8("confirm|" + serverPeerID + "|" + clientPeerID + "|") || clientNonce || serverNonce
)
```

Note the trailing `|` immediately before `clientNonce || serverNonce`.

9. Send `pairComplete` (`0x02`) and shut down the temporary pairing listener:

```json
{
  "serverPeerID": "9A5F12B0-...",
  "serverDisplayName": "Studio Mac",
  "serverDeviceModel": "Mac15,12",
  "serverEphemeralPublicKey": "<base64-32-bytes>",
  "serverNonce": "<base64-32-bytes>",
  "serverProof": "<base64-32-bytes>",
  "syncPort": 51820
}
```

### 4.4 Client Completion

The client validates `serverNonce.count == 32`, computes `sharedSecret = X25519(clientPriv, serverPub)`, derives `peerPSK` with the exact HKDF inputs in Section 4.3, verifies `serverProof` in constant time, saves `(serverPeerID, peerPSK)`, closes the pairing connection, and connects to the authenticated sync listener using `identity = clientPeerID` and `psk = peerPSK`.

---

## 5. Binary Wire Framing (`SKS2`)

Every message on both pairing and sync connections uses a 14-byte big-endian binary header followed immediately by `payloadLen` bytes.

### 5.1 Frame Header Layout (14 Bytes)

| Offset | Size | Endianness | Type | Field | Constraints / Semantics |
| --- | --- | --- | --- | --- | --- |
| `0` | 4 | Big-endian | `UInt32` | `magic` | Must equal `0x534B5332` (ASCII `"SKS2"`). |
| `4` | 1 | N/A | `UInt8` | `version` | Must equal `2`. |
| `5` | 1 | N/A | `UInt8` | `msgType` | Message type code (Section 5.3). |
| `6` | 2 | Big-endian | `UInt16` | `streamID` | Logical stream or request correlation ID (`0` on control lane). Server echoes `streamID` in replies. |
| `8` | 2 | Big-endian | `UInt16` | `flags` | Bitmask (Section 5.2). |
| `10` | 4 | Big-endian | `UInt32` | `payloadLen` | Payload length in bytes (`0` to `8388608` inclusive, max 8 MiB). |
| `14` | `payloadLen` | N/A | `[UInt8]` | `payload` | UTF-8 JSON or compact binary payload. |

Receivers MUST reject and close the connection on invalid `magic`, unsupported `version`, unknown `msgType`, or `payloadLen > 8388608`.

### 5.2 Frame Flags (`flags` Bitmask)

| Bit | Value | Constant | Meaning |
| --- | --- | --- | --- |
| 0 | `0x0001` | `binaryPayload` | Payload uses compact binary envelope (`metaLen | metaJSON | rawBytes`). |
| 1 | `0x0002` | `endOfStream` | Final chunk or single-frame complete binary transfer (`fileChunkResp` with `isEOF=true`, and `artworkResp`). |
| 2 | `0x0004` | `compressed` | Reserved for future payload compression; must be `0` in version `2`. |

### 5.3 JSON Encoding Conventions

All JSON frames and binary metadata headers use:
- UTF-8 encoding
- **Dates**: numeric milliseconds since Unix epoch (`1970-01-01T00:00:00Z`), matching Swift `JSONEncoder.DateEncodingStrategy.millisecondsSince1970` (integer or floating-point milliseconds accepted on decode)
- **Binary fields (`Data`)**: standard RFC 4648 Base64 strings
- **UUIDs**: canonical uppercase or lowercase hyphenated RFC 4122 strings
- **Optional fields**: omitted or `null` when absent

### 5.4 Compact Binary Payload Envelope (`binaryPayload` Flag `0x0001`)

Used by `fileChunkResp` (`0x31`) and `artworkResp` (`0x33`) to eliminate Base64 overhead during bulk transfer:

| Offset | Size | Type | Field |
| --- | --- | --- | --- |
| `0` | 4 | `UInt32` BE | `metaLen` (byte length of UTF-8 JSON metadata header) |
| `4` | `metaLen` | `[UInt8]` | `metaJSON` |
| `4 + metaLen` | `payloadLen - 4 - metaLen` | `[UInt8]` | `rawBytes` (raw audio chunk bytes or raw image bytes) |

### 5.5 Message Type Registry

| Code | Name | Direction | Reply `msgType` | Encoding |
| --- | --- | --- | --- | --- |
| `0x01` | `pairInit` | Client -> Server (pairing listener only) | `0x02` or `0x7F` | JSON |
| `0x02` | `pairComplete` | Server -> Client (pairing listener only) | N/A | JSON |
| `0x10` | `hello` | Bidirectional | `0x10` or `0x7F` | JSON |
| `0x11` | `scopeGet` | Client -> Server | `0x11` or `0x7F` | JSON |
| `0x12` | `scopeUpdate` | Client -> Server | `0x12` or `0x7F` | JSON |
| `0x20` | `changeLogReq` | Client -> Server | `0x21` or `0x7F` | JSON |
| `0x21` | `changeLogResp` | Server -> Client | N/A | JSON |
| `0x22` | `mutationPush` | Client -> Server | `0x23` or `0x7F` | JSON |
| `0x23` | `mutationAck` | Server -> Client | N/A | JSON |
| `0x30` | `fileChunkReq` | Client -> Server | `0x31` or `0x7F` | JSON |
| `0x31` | `fileChunkResp` | Server -> Client | N/A | Binary (`0x0001`, optional `0x0002`) |
| `0x32` | `artworkReq` | Client -> Server | `0x33` or `0x7F` | JSON |
| `0x33` | `artworkResp` | Server -> Client | N/A | Binary (`0x0001 \| 0x0002`) |
| `0x40` | `storageFull` | Client -> Server (one-way notice) | None | JSON |
| `0x50` | `studioLinkControl` | Client -> Server | `0x51` or `0x7F` | JSON |
| `0x51` | `studioLinkMeters` | Bidirectional | `0x51` or `0x7F` | Empty request, JSON reply |
| `0x52` | `studioLinkHandoff` | Client -> Server | `0x52` or `0x7F` | JSON |
| `0x53` | `sidecarSync` | Client -> Server | `0x53` or `0x7F` | JSON |
| `0x7F` | `error` | Bidirectional | N/A | JSON |

Codes `0x50` to `0x53` are optional: a peer that only syncs music never needs to send them.

Note: `scopeGet` (`0x11`) and `scopeUpdate` (`0x12`) both return `SyncScopeResponseMessage` using the same `msgType` code as the request (`0x11` and `0x12`, respectively). Sending `pairInit` on the authenticated listener or sending sync RPCs on the pairing listener yields `error` (`0x7F`) with code `"protocolViolation"`.

---

## 6. Message Payload Schemas

### 6.1 `hello` (`0x10`, Request and Response)

```json
{
  "peerID": "E621E1F8-...",
  "displayName": "iPhone 16 Pro",
  "deviceModel": "iPhone17,1",
  "protocolVersion": 2,
  "capabilities": ["tcp-pool", "quic", "aac256", "studio-sync"],
  "latestChangeSeq": 412,
  "availableStorageBytes": 42949672960,
  "peerAuthProof": "(32 bytes, Base64)"
}
```

- `availableStorageBytes` is optional (`null` or omitted on server responses).
- `peerAuthProof` (32 bytes, Base64) proves which paired peer is connected, because the TLS layer does not always report which key was used. It is `HMAC-SHA256(key: peerPSK, message: "sonokeep-tls-peer-bind-v1|" || peerID || 0x7C || channelSecret)`, where `channelSecret` is 32 bytes from the TLS keying material exporter (RFC 5705, label `"EXPORTER-sonokeep-peer-bind-v1"`, no context). The proof only works on the connection it was made for. Always send it: a server that has more than one paired peer answers `unauthorized` without it.
- Send `hello` first on the control connection. Until the server knows who is connected, every request that needs an identity returns `unauthorized`.
- Server responds with its own `SyncHelloMessage` containing its `serverPeerID`, `serverDisplayName`, `serverDeviceModel`, `protocolVersion: 2`, `capabilities`, and current `latestChangeSeq`.

### 6.2 `scopeGet` (`0x11`) and `scopeUpdate` (`0x12`)

Request (`scopeGet`, `0x11`):
```json
{ "peerID": "E621E1F8-..." }
```

Request (`scopeUpdate`, `0x12`):
```json
{
  "peerID": "E621E1F8-...",
  "scope": {
    "syncEntireLibrary": false,
    "albumKeys": ["miles davis|kind of blue"],
    "artistNames": ["Miles Davis"],
    "manualPlaylistIDs": ["11111111-2222-3333-4444-555555555555"],
    "smartPlaylistIDs": [],
    "includeMostPlayedCount": 100,
    "includeRecentlyAddedCount": 50,
    "spaceLimitBytes": 32000000000,
    "saveSpaceTranscodeAAC256": false,
    "keepScreenAwakeWhileSyncing": true,
    "allowOvernightChargingTopUp": false
  }
}
```

Canonical `albumKeys` entries use `"<normalizedAlbumArtist>|<normalizedBaseAlbum>"` (Unicode NFC, trimmed, collapsed spaces, lowercased, trailing disc suffixes such as `(Disc 1)` or `[CD 2]` stripped, and `"various artists"` for compilations).

Response (on `0x11` for `scopeGet`, on `0x12` for `scopeUpdate`):
```json
{
  "scope": { "...SyncScopeConfiguration..." },
  "matchedTrackCount": 1420,
  "estimatedTransferBytes": 45123456789,
  "skippedUnsupportedCount": 3,
  "skippedUnsupportedSummary": "Skipped 3 WMA files not supported on iPhone and iPad."
}
```

### 6.3 `changeLogReq` (`0x20`) and `changeLogResp` (`0x21`)

Request (`0x20`):
```json
{
  "afterSeq": 0,
  "limit": 2000
}
```

- `afterSeq == 0`: initial full scoped snapshot. Server returns all scoped `tracks` (with `contentSHA256` and deduplicated `artworkHash` populated), scoped `manualPlaylists`, scoped `smartPlaylists`, plus `change_log` entries and `latestSeq`.
- `afterSeq > 0`: incremental delta query returning only `change_log` entries with `seq > afterSeq` (up to `limit`) and the corresponding updated `tracks`, `manualPlaylists`, and `smartPlaylists` in scope.
- Clients page until `hasMore == false`, advancing `afterSeq` to the highest `entry.seq` received (or `latestSeq` once `hasMore == false`).
- `limit` is clamped to `1...10000`. The server may return fewer entries than `limit`, with `hasMore: true`, to keep the response inside the 8 MiB frame.
- `snapshotCursor` (optional string) asks for the full scoped snapshot in pages that fit the frame limit. Send `""` for the first page, then each response's `nextSnapshotCursor`, until it is `null` or omitted. The cursor is opaque. The first page also carries `entries` after `afterSeq`, the playlists, and `studioCustomisation`; later pages carry only `tracks` and `playlistSnapshots`. Clients should use it for the first sync and again whenever the scope changes, because the change log lists edits, not music that was already in the library.

Response (`0x21`):
```json
{
  "entries": [
    {
      "seq": 413,
      "entityType": "track",
      "entityID": "A1B2C3D4-...",
      "op": "rating",
      "payloadJSON": "{}",
      "originDeviceID": "9A5F12B0-...",
      "updatedAt": 1765341923000
    }
  ],
  "latestSeq": 413,
  "hasMore": false,
  "tracks": [ "...Track objects..." ],
  "manualPlaylists": [ "...ManualPlaylist objects..." ],
  "smartPlaylists": [ "...SmartPlaylist objects..." ],
  "playlistSnapshots": [ "...SyncPlaylistSnapshot objects (see 6.4)..." ],
  "nextSnapshotCursor": null,
  "studioCustomisation": {
    "appearance": { "...StudioAppearancePreferences..." },
    "updatedAt": 1765341923000,
    "originDeviceID": "9A5F12B0-..."
  }
}
```

- `playlistSnapshots` is optional and holds the entry-level form (stable `entryID`s and tombstones) of the manual playlists being sent. Merge it instead of building entries from `manualPlaylists`, so removals and moves made on the host carry over.
- `studioCustomisation` is optional (`null` or omitted on peers that do not advertise `"studio-sync"`). When present, peers merge it via deterministic Last-Write-Wins on `updatedAt` (millisecond precision, lexical `originDeviceID` tie-break). A peer that cannot show a stored look keeps it unchanged and passes it on.

Valid `entityType` strings: `"track"`, `"manualPlaylist"`, `"smartPlaylist"`, `"artwork"`.
Valid `op` strings: `"upsert"`, `"delete"`, `"rating"`, `"loved"`, `"playDelta"`, `"tagEdit"`, `"playlistMutation"`.

### 6.4 `mutationPush` (`0x22`) and `mutationAck` (`0x23`)

Request (`0x22`):
```json
{
  "batchID": "550E8400-E29B-41D4-A716-446655440000",
  "originDeviceID": "E621E1F8-...",
  "playDeltas": [
    {
      "trackID": "A1B2C3D4-...",
      "playCountDelta": 2,
      "skipCountDelta": 0,
      "lastPlayed": 1765341800000
    }
  ],
  "ratingUpdates": [
    {
      "trackID": "A1B2C3D4-...",
      "rating": 80,
      "updatedAt": 1765341810000,
      "originDeviceID": "E621E1F8-..."
    }
  ],
  "lovedUpdates": [
    {
      "trackID": "A1B2C3D4-...",
      "isLoved": true,
      "updatedAt": 1765341815000,
      "originDeviceID": "E621E1F8-..."
    }
  ],
  "playlistSnapshots": [
    {
      "playlistID": "11111111-2222-3333-4444-555555555555",
      "name": "Late Night",
      "description": "",
      "metadataUpdatedAt": 1765341820000,
      "originDeviceID": "E621E1F8-...",
      "entries": [
        {
          "entryID": "22222222-3333-4444-5555-666666666666",
          "trackID": "A1B2C3D4-...",
          "orderKey": 1.0,
          "addedAt": 1765341000000,
          "updatedAt": 1765341820000,
          "deletedAt": null,
          "originDeviceID": "E621E1F8-..."
        }
      ]
    }
  ],
  "tagEdits": [
    {
      "trackID": "A1B2C3D4-...",
      "userEditedFields": ["title", "year"],
      "updatedAt": 1765341830000,
      "originDeviceID": "E621E1F8-...",
      "title": "So What (Mono)",
      "year": 1959
    }
  ],
  "studioCustomisation": {
    "appearance": { "...StudioAppearancePreferences..." },
    "updatedAt": 1765341835000,
    "originDeviceID": "E621E1F8-..."
  }
}
```

Optional metadata fields supported on each `SyncTrackTagEdit` item: `title`, `artists`, `album`, `albumArtists`, `genres`, `composers`, `year`, `trackNumber`, `trackTotal`, `discNumber`, `discTotal`, `comment`, `grouping`, `lyricsPlain`, `lyricsSyncedLRC`, `isCompilation`, `customFields` (`[String: [String]]`), `work`, `movement`, `movementNumber`, `movementTotal`, `conductors`, `orchestra`. Only fields named in `userEditedFields` are merged.

Ratings use the 0 to 100 scale (`0` = unrated, `20` = 1 star, `40` = 2 stars, `60` = 3 stars, `80` = 4 stars, `100` = 5 stars).

Response (`0x23`):
```json
{
  "batchID": "550E8400-E29B-41D4-A716-446655440000",
  "alreadyApplied": false,
  "appliedCount": 4,
  "serverLatestSeq": 417
}
```

If the server has already applied `batchID` for that peer, it performs no mutations and replies with `"alreadyApplied": true, "appliedCount": 0`.

### 6.5 `fileChunkReq` (`0x30`) and `fileChunkResp` (`0x31`)

Request (`0x30`, JSON):
```json
{
  "contentSHA256": "e3b0c44298fc1c149afbf4c8996fb924...",
  "byteOffset": 0,
  "maxLength": 524288,
  "preferAAC256": false
}
```

- `defaultChunkSize`: `524288` bytes (512 KiB). Server accepts `1` to `8384512` (`8 MiB - 4096`).
- `preferAAC256`: when `true` and the source track is lossless PCM, the host may serve a cached AAC 256 kbps transcode while preserving the original source file untouched on disk.

Response (`0x31`, compact binary payload with flag `0x0001`, plus `0x0002` when `isEOF == true`):
`metaJSON`:
```json
{
  "contentSHA256": "e3b0c44298fc1c149afbf4c8996fb924...",
  "byteOffset": 0,
  "totalBytes": 34567890,
  "isEOF": false,
  "fileSHA256": "e3b0c44298fc1c149afbf4c8996fb924...",
  "isTranscodedAAC256": false,
  "chunkSHA256": "9f86d081884c7d659a2feaa0c55ad015..."
}
```
Followed immediately by raw audio bytes (`rawBytes`).

- `contentSHA256` identifies the canonical source track.
- `fileSHA256` is the lowercase hex SHA-256 of the served byte stream (equals `contentSHA256` for bit-exact originals; equals the transcoded file's SHA-256 when `isTranscodedAAC256 == true`).
- `chunkSHA256` is the lowercase hex SHA-256 of `rawBytes` in this frame.

### 6.6 `artworkReq` (`0x32`) and `artworkResp` (`0x33`)

Request (`0x32`, JSON):
```json
{
  "artworkSHA256": "a4f3..."
}
```

Response (`0x33`, compact binary payload with flags `0x0001 | 0x0002`):
`metaJSON`:
```json
{
  "artworkSHA256": "a4f3...",
  "mimeType": "image/jpeg",
  "width": 1200,
  "height": 1200,
  "byteCount": 184320
}
```
Followed immediately by raw image bytes (`rawBytes`). Clients should deduplicate artwork by `artworkSHA256` once per album rather than requesting per track.

### 6.7 `storageFull` (`0x40`, One-Way Client Notice)

```json
{
  "requiredBytes": 314572800,
  "availableBytes": 209715200,
  "shortfallBytes": 104857600,
  "pausedContentSHA256": "e3b0c442..."
}
```

Sent before pausing a download when available device storage drops below `remainingBytes + safetyReserveBytes` (default safety reserve: `250 MiB` = `262144000` bytes). The partial `.skpart` file is preserved on disk for clean resume once space is freed.

### 6.8 Remote control: `studioLinkControl` (`0x50`), `studioLinkMeters` (`0x51`), `studioLinkHandoff` (`0x52`)

Lets a paired peer control playback on the host, read its levels, and take over the queue.

`studioLinkControl` request:
```json
{ "action": "setVolume", "doubleValue": 0.5 }
```

| `action` | Extra field |
| --- | --- |
| `play`, `pause`, `togglePlayPause`, `next`, `previous`, `stop`, `toggleEQBypass`, `requestHandoff` | none |
| `seek` | `doubleValue`: position in seconds, `0` or more |
| `setVolume` | `doubleValue`: `0.0` to `1.0` |
| `selectOutputDevice` | `stringValue`: `uid` of one of `availableOutputs` |

The reply is a `studioLinkMeters` frame. Send `studioLinkMeters` with an empty payload to get the same data without a command:
```json
{
  "trackTitle": "Blue in Green",
  "artistName": "Miles Davis",
  "albumName": "Kind of Blue",
  "currentTimeSeconds": 61.4,
  "durationSeconds": 337.0,
  "isPlaying": true,
  "volumeLinear": 0.5,
  "isEQBypassed": false,
  "sampleRateHz": 96000,
  "bitDepth": 24,
  "isBitPerfect": false,
  "leftRMSdBFS": -21.3, "rightRMSdBFS": -20.8,
  "leftPeakdBFS": -9.1, "rightPeakdBFS": -8.7,
  "momentaryLUFS": -19.8, "shortTermLUFS": -20.4, "integratedLUFS": -21.0,
  "correlation": 0.82,
  "clippedSampleCount": 0,
  "outputDeviceName": "MacBook Speakers",
  "currentOutputUID": "BuiltInSpeakerDevice",
  "availableOutputs": [{ "uid": "BuiltInSpeakerDevice", "name": "MacBook Speakers", "isActive": true }],
  "updatedAt": 1766000000000,
  "controlAck": { "accepted": true }
}
```

`controlAck` says whether the command was carried out: `accepted`, and when it was not, `errorMessage`. Check it, because a refused command still gets a normal reply. Every other field may be missing; treat a missing level as silence.

`studioLinkHandoff` request and reply:
```json
{
  "originDeviceName": "iPhone",
  "queueTrackIDs": ["5B1C..."],
  "currentIndex": 0,
  "positionSeconds": 61.4,
  "isPlaying": true,
  "capturedAt": 1766000000000
}
```

`albumSessionAlbumKey` is optional. The reply has the same shape and carries a `controlAck`.

### 6.9 `sidecarSync` (`0x53`): Notes, Bookmarks and Play History

Exchanges what a listener adds around the music. Each side sends what it has, and each merges what it receives.

```json
{
  "originDeviceID": "E621E1F8-...",
  "playEvents": [], "albumNotes": [], "bookmarks": [], "practiceLoops": [], "marginalia": [],
  "savedQueues": [], "physicalEditions": [], "physicalEditionLinks": [], "hearingDoseRecords": [],
  "tombstones": [{ "entityKind": "...", "entityID": "...", "deletedAt": 1766000000000 }],
  "pageIndex": 0,
  "totalPages": 1
}
```

- Any list may be missing and then counts as empty. Record fields are the `Codable` types named in `SKS3SidecarBundle` (`Sources/SonoKeepCore/WaveN/WaveNCollectorModels.swift`).
- `tombstones` record deletions, so a deleted note does not come back from another device.
- **Large requests**: split the lists over several frames with `pageIndex` `0` to `totalPages - 1`. The host answers every page except the last with an empty bundle whose `totalPages` is `0`, and the last with its own data.
- **Large replies**: when the reply's `totalPages` is more than `1`, ask for the others by sending a bundle with only `originDeviceID` and `requestedResponsePageIndex`. The reference host keeps each page under 4 MiB.

### 6.10 `error` (`0x7F`, Bidirectional)

```json
{
  "code": "fileNotFound",
  "message": "No track found for content hash e3b0c442...",
  "retryable": false
}
```

All 12 `SyncErrorCode` string values:
- `protocolViolation`
- `unauthorized`
- `pairingExpired`
- `pairingInvalidCode`
- `pairingLockedOut`
- `pairingAlreadyUsed`
- `fileNotFound`
- `artworkNotFound`
- `checksumMismatch`
- `storageFull`
- `unsupportedFormat`
- `internalError`

---

## 7. Parallel Transfer, Staging, and Resume Semantics

1. **Control and data lanes**: Clients open 1 persistent TLS 1.2 PSK control connection (`hello`, `scopeGet`, `scopeUpdate`, `changeLogReq`, `mutationPush`, `artworkReq`, `storageFull`, and the optional `0x50` to `0x53`) and `1` to `8` parallel TLS 1.2 PSK data connections (default `4` lanes) for `fileChunkReq` / `fileChunkResp`.
2. **Staging file**: Incoming audio writes to `<stagingDir>/<sanitizedContentSHA256>.skpart`. If `.skpart` already exists, its current byte length is used as the initial `byteOffset`.
3. **Probe and stale reset**: The client requests the first chunk from `currentByteOffset` to learn `totalBytes` and `fileSHA256`. If `totalBytes < currentByteOffset` (for example, transcode mode changed), truncate `.skpart` to `0` and restart from offset `0`.
4. **Windowed parallel pulls**: Remaining chunks are prefetched concurrently across the `1..8` data lanes in contiguous windows (`chunkSize` clamped to `16 KiB` through `4 MiB`, default `512 KiB`) and appended to `.skpart` in strict ascending byte-offset order so `.skpart` always stays a valid resumable prefix.
5. **Per-chunk and full-file verification**:
   - Every chunk is verified against `chunkSHA256` before writing; mismatched chunks are retried up to `3` times without advancing the file offset.
   - At `isEOF == true` and `currentOffset == totalBytes`, flush `.skpart`, hash the full file with SHA-256, verify equality with `fileSHA256`, and atomically rename/replace into the final destination path. On final mismatch, delete `.skpart` and treat the transfer as corrupted.
6. **Content deduplication**: If a local file with matching `contentSHA256` already exists on the client, skip `fileChunkReq` completely.

---

## 8. Two-Way Merge Semantics (`SyncMergeEngine`)

All peers implement identical deterministic merge rules:

1. **Monotonic timestamps**: Whenever a peer stamps a local mutation (`ratingUpdatedAt`, `lovedUpdatedAt`, `tagsUpdatedAt`, playlist `updatedAt`), it computes `nextMonotonicTimestamp(after: previous, now: now)`: if `now <= previous`, use `previous + 0.001s`.
2. **Last-Write-Wins tie-break (`shouldIncomingWin`)**:
   - If local timestamp is `nil`, incoming wins.
   - Strictly greater Unix timestamp wins.
   - Equal timestamps break ties lexicographically by `originDeviceID`: incoming wins if `incomingOrigin > localOrigin`.
3. **Play and skip counts (idempotent deltas)**:
   - Clients send `playCountDelta = max(0, localPlayCount - playCountSyncedBaseline)` and `skipCountDelta = max(0, localSkipCount - skipSyncedBaseline)` under a fresh `batchID`.
   - Receivers ignore any `batchID` already recorded for that peer (`alreadyApplied = true`), add positive deltas, update `lastPlayed = max(local, incoming)`, and atomically record `batchID`.
4. **Ratings and loved flags**: Resolved independently per track using `shouldIncomingWin`.
5. **Playlists (entry-level with tombstones)**:
   - Playlist `name` and `description` merge via `shouldIncomingWin` on `metadataUpdatedAt`.
   - Entries merge by `entryID`: entries present on only one side survive; entries on both sides take the version winning `shouldIncomingWin` on `effectiveTimestamp = max(updatedAt, deletedAt)`.
   - An entry is deleted when `deletedAt != nil && deletedAt >= updatedAt`.
   - Live entries sort deterministically by `(orderKey ASC, addedAt ASC, entryID.uuidString ASC)`.
6. **Track tag edits**:
   - Only fields present in `incoming.userEditedFields` are eligible.
   - Disjoint fields not edited locally are applied regardless of delivery order; overlapping fields resolve via per-field LWW timestamps (`shouldIncomingWin`).
   - Host write policy: if the host runs in Library Only mode (`TagWritePolicy.neverModifyFiles`), merged tags update the database only and never modify audio files on disk.
7. **Explicit-consent deletions**: Tracks absent on a remote peer are never deleted unless their UUID appears in an explicit user-confirmed deletion set (`explicitlyConsentedDeletions`).

---

## 9. Supported Audio Formats on Mobile Peers

| Status | Formats | File Extensions |
| --- | --- | --- |
| Supported (lossless) | FLAC, ALAC, WAV, AIFF, WavPack, Monkey's Audio (APE) | `.flac`, `.alac`, `.m4a`, `.wav`, `.wave`, `.aif`, `.aiff`, `.aifc`, `.wv`, `.ape` |
| Supported (lossy) | AAC, MP3, Ogg Vorbis, Opus | `.aac`, `.m4a`, `.mp4`, `.mp3`, `.ogg`, `.oga`, `.opus` |
| Supported (converted to PCM) | DSD (DSF, DFF) | `.dsf`, `.dff` |
| Refused on iOS/iPadOS | WMA | `.wma` |

Hosts report skipped unsupported tracks honestly in `SyncScopeResponseMessage.skippedUnsupportedCount` and `skippedUnsupportedSummary`.

---

## 10. Third-Party Peer Implementation Checklist (Linux / NAS / Android)

To interoperate cleanly with SonoKeep on macOS and iOS:

1. **TLS stack**: Enable TLS 1.2 PSK with `TLS_PSK_WITH_AES_256_GCM_SHA384` (`0x00A9`) and `TLS_PSK_WITH_AES_128_GCM_SHA256` (`0x00A8`) (supported out of the box in OpenSSL, BoringSSL, GnuTLS, WolfSSL, and Rustls/OpenSSL bridges).
2. **Framing**: Implement the 14-byte big-endian `SKS2` header with strict `magic`, `version == 2`, and `payloadLen <= 8388608` validation, echoing `streamID` on every response.
3. **Dates and binary JSON**: Encode and decode JSON timestamps as epoch milliseconds (not ISO-8601 strings) and JSON `Data` fields as standard Base64.
4. **Pairing proofs**: Verify the exact byte boundaries on `codeProof` (`clientPeerID || 0x7C || clientPub || clientNonce`) and `serverProof` (`"confirm|" || serverPeerID || "|" || clientPeerID || "|" || clientNonce || serverNonce`).
5. **mDNS**: Advertise `_sonokeep-sync._tcp` with TXT keys `ver`, `id`, `name`, `pair`, `caps` (and `pairPort` plus `_sonokeep-pair._tcp` only while pairing is open).
6. **Resumable downloads**: Stage audio into `.skpart`, verify `chunkSHA256` on every frame, verify `fileSHA256` before atomic rename, and send `storageFull` (`0x40`) before exhausting disk space.
