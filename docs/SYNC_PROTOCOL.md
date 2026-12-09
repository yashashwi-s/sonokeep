# SonoKeep Wi-Fi Sync Protocol v2 (`SKS2`)

This document specifies the local-network synchronization protocol between SonoKeep on macOS (server) and SonoKeep on iPhone and iPad (client). It matches the implementation in `Sources/SonoKeepSync/` and `Sources/SonoKeepCore/Sync/`.

## 1. Design Principles

- **Local-only, zero cloud**: All discovery, pairing, metadata sync, artwork transfer, and audio file transfer happen directly over local Wi-Fi or peer-to-peer Wi-Fi (AWDL). No account, relay server, or external network call is used.
- **Mac listens, iPhone/iPad pulls**: The Mac app advertises a Bonjour service and listens for incoming authenticated TLS-PSK connections. The iPhone or iPad discovers the Mac, connects, negotiates scope and deltas, pushes mobile changes, and pulls missing audio and artwork files.
- **Authenticated encryption on every byte**: Pairing uses an ephemeral TLS 1.2 PSK derived from a single-use 6-digit code, upgraded via X25519 key agreement to a fresh random 256-bit per-peer PSK stored in Keychain. All subsequent sync connections require the persistent 256-bit PSK.
- **Resumable and integrity-checked**: Audio transfers stream into `.skpart` staging files with byte-exact resume and full SHA-256 verification before atomic commit into the mobile library.
- **No silent data loss**: Play counts merge by idempotent deltas, ratings and loved flags merge by Last-Write-Wins timestamps, playlists merge by entry-level timestamps and tombstones, and tracks are never deleted without explicit user consent.

---

## 2. Discovery (Bonjour + Peer-to-Peer)

- **Service type**: `_sonokeep-sync._tcp` (authenticated sync listener) and `_sonokeep-pair._tcp` (temporary isolated pairing listener advertised only while a single-use 6-digit pairing window is open)
- **Domain**: `local.`
- **Peer-to-peer**: Both `NWListener` and `NWBrowser` / `NWConnection` enable `NWParameters.includePeerToPeer = true`. This supports standard LAN Wi-Fi and direct peer-to-peer Wi-Fi when devices are not on the same access point.
- **macOS Entitlement**: The macOS app requires `com.apple.security.network.server = true` alongside `com.apple.security.network.client = true`.
- **iOS Info.plist**: The iOS/iPadOS app declares `NSLocalNetworkUsageDescription` and includes `_sonokeep-sync._tcp` and `_sonokeep-pair._tcp` in `NSBonjourServices`.

### TXT Record Keys

| Key | Example | Description |
| --- | --- | --- |
| `ver` | `2` | Protocol version (`SyncWireConstants.protocolVersion`). |
| `id` | `E621E1F8-C36C-...` | Stable peer identifier (`peerID`) of the Mac library. |
| `name` | `Studio MacBook Pro` | Human-readable display name (truncated to 63 UTF-8 bytes). |
| `pair` | `1` or `0` | `1` when a single-use 6-digit pairing window is open; `0` otherwise. |
| `pairPort` | `54321` | Present only while `pair=1`; TCP port of the isolated ephemeral pairing listener. |
| `caps` | `tcp-pool,quic,aac256` | Comma-separated transport and transcode capabilities. |

---

## 3. Pairing Flow (6-Digit Code -> Persistent 256-Bit PSK)

Pairing establishes a unique 256-bit pre-shared key (`peerPSK`) for each `(macPeerID, mobilePeerID)` pair without any certificate authority or cloud service.

### 3.1 Pairing Code Lifecycle on Mac

1. The user requests pairing on Mac. `SyncPairingManager` generates a cryptographically random 6-digit numeric code (`000000` through `999999`) via `SecRandomCopyBytes`.
2. Each pairing session records:
   - `sessionID: UUID`
   - `code: String` (6 ASCII digits)
   - `createdAt: Date`
   - `expiresAt = createdAt + 180 seconds`
   - `maxAttempts = 5` (constant-time verification; after 5 failed attempts the session locks out permanently)
   - `isConsumed: Bool`
3. As soon as one device completes pairing, `isConsumed` becomes `true` and the 6-digit code is erased from memory. It is never accepted again.

### 3.2 Ephemeral Pairing TLS-PSK Derivation

Both Mac (while the pairing session is open) and Phone (after the user types the 6-digit code) derive the ephemeral pairing PSK via HKDF-SHA256 (`CryptoKit.HKDF<SHA256>`):

- **Input Key Material (IKM)**: UTF-8 bytes of the 6-digit code (e.g. `"482910"`).
- **Salt**: UTF-8 bytes of `"sonokeep-pair-v2-salt"`.
- **Info**: UTF-8 bytes of `"sonokeep-pair-v2"`.
- **Output length**: 32 bytes (256 bits).
- **PSK Identity**: UTF-8 bytes of `"sonokeep-pair-v2"`.

The Mac opens an isolated temporary pairing listener using TLS 1.2 PSK with this ephemeral key, advertised as `_sonokeep-pair._tcp` (and with `pair=1` + `pairPort=<port>` in the `_sonokeep-sync._tcp` TXT record) only while a pairing window is active. Keeping the pairing listener separate from the authenticated sync listener guarantees that an ephemeral 6-digit code connection can never reach sync RPCs (`hello`, `changeLogReq`, `mutationPush`, `fileChunkReq`). `SyncClientSession.pair(with:)` accepts either `discoveredMac.endpoint` (automatically redirecting `_sonokeep-sync._tcp` to `_sonokeep-pair._tcp`), `discoveredMac.pairingEndpoint`, or a direct `.hostPort` pairing endpoint.

### 3.3 X25519 Key Exchange & Persistent PSK Derivation

Once the ephemeral TLS 1.2 PSK connection is established:

1. **Phone sends `pairInit` (type `0x01`)**:
   - `clientPeerID: String`
   - `clientDisplayName: String`
   - `clientDeviceModel: String`
   - `clientEphemeralPublicKey: Data` (32-byte raw X25519 public key)
   - `clientNonce: Data` (32 random bytes from `SecRandomCopyBytes`)
   - `codeProof: Data` (HMAC-SHA256 over `clientPeerID || clientEphemeralPublicKey || clientNonce` keyed by the ephemeral pairing PSK)
2. **Mac verifies**:
   - Session exists, is not expired (`now <= expiresAt`), is not locked out (`failedAttempts < 5`), and is not consumed.
   - Verifies `codeProof` in constant time. On mismatch, increments `failedAttempts`, returns `error(code: .pairingInvalidCode)` or `error(code: .pairingLockedOut)`, and closes the connection.
   - Generates a fresh Mac X25519 ephemeral keypair (`Curve25519.KeyAgreement.PrivateKey`) and 32-byte `serverNonce`.
   - Computes X25519 `sharedSecret = serverPrivateKey.sharedSecretFromKeyAgreement(with: clientPublicKey)`.
   - Derives the fresh 256-bit persistent `peerPSK` via HKDF-SHA256:
     - **IKM**: `sharedSecret` (32 bytes)
     - **Salt**: `SHA256(clientNonce || serverNonce)` (32 bytes)
     - **Info**: UTF-8 `"sonokeep-peer-psk-v2|" + serverPeerID + "|" + clientPeerID`
     - **Output length**: 32 bytes (256 bits)
   - Computes `serverProof = HMAC-SHA256(key: peerPSK, data: "confirm|" + serverPeerID + "|" + clientPeerID + clientNonce + serverNonce)`.
   - Marks the 6-digit code session consumed and invalidates it immediately.
   - Stores `peerPSK` in Keychain under service `"audio.sonokeep.sync.psk"` with account `clientPeerID`.
3. **Mac sends `pairComplete` (type `0x02`)**:
   - `serverPeerID: String`
   - `serverDisplayName: String`
   - `serverDeviceModel: String`
   - `serverEphemeralPublicKey: Data` (32-byte raw X25519 public key)
   - `serverNonce: Data` (32 random bytes)
   - `serverProof: Data`
   - `syncPort: UInt16` (the Mac's authenticated sync listener port, if separate from the pairing port)
4. **Phone completes**:
   - Computes the identical X25519 `sharedSecret` and derives `peerPSK` with the exact same HKDF parameters.
   - Verifies `serverProof` in constant time.
   - Stores `peerPSK` in Keychain under service `"audio.sonokeep.sync.psk"` with account `serverPeerID`.
   - Closes the ephemeral pairing connection and reconnects using the persistent `peerPSK` and identity `clientPeerID`.

Because `peerPSK` combines fresh ephemeral X25519 key agreement with 256 bits of fresh randomness from both sides, passive observation of the 6-digit code cannot compromise the persistent key.

---

## 4. Transport Security (Network.framework TLS 1.2 PSK)

All post-pairing control and data connections use Apple `Network.framework` with TLS 1.2 Pre-Shared Key authentication:

- **Minimum TLS version**: `sec_protocol_options_set_min_tls_protocol_version(tlsOptions, .TLSv12)`
- **Maximum TLS version**: `sec_protocol_options_set_max_tls_protocol_version(tlsOptions, .TLSv12)`
- **Cipher suites**:
  - `TLS_PSK_WITH_AES_256_GCM_SHA384` (`0x00A9`)
  - `TLS_PSK_WITH_AES_128_GCM_SHA256` (`0x00A8`)
- **PSK configuration**: `sec_protocol_options_add_pre_shared_key(tlsOptions, pskDispatchData, identityDispatchData)`
  - On client connections, `identity` is the client's `peerID` (UTF-8) and `psk` is the 32-byte persistent `peerPSK` fetched from Keychain for the target Mac.
  - On the Mac server, `sec_protocol_options_add_pre_shared_key` registers all currently paired peers' `(psk, clientPeerID)` pairs (and is refreshed whenever a peer is paired or unpaired).
- **Peer-to-peer**: `parameters.includePeerToPeer = true` on both TCP and QUIC parameter builders.

### Keychain Storage (`SyncKeychainStore`)

- **Service**: `"audio.sonokeep.sync.psk"`
- **Account**: `<peerID>` (UUID string of the remote peer)
- **Accessibility**: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
- **Value**: Raw 32-byte `peerPSK` (never synced to iCloud Keychain).

---

## 5. Binary Wire Framing (`SKS2`)

Every message sent over a control or data stream is framed with a fixed 14-byte big-endian binary header implemented as an `NWProtocolFramerImplementation` (`SyncFramer`).

### 5.1 Frame Header Layout (14 bytes)

| Offset | Size | Type | Field | Description |
| --- | --- | --- | --- | --- |
| `0` | 4 | `UInt32` BE | `magic` | Constant `0x534B5332` (ASCII `"SKS2"`). |
| `4` | 1 | `UInt8` | `version` | Protocol version `2`. |
| `5` | 1 | `UInt8` | `msgType` | Message type code (table below). |
| `6` | 2 | `UInt16` BE | `streamID` | Logical stream/request identifier (`0` for control lane). |
| `8` | 2 | `UInt16` BE | `flags` | Bitmask: `0x0001` = binary payload, `0x0002` = EOF/final chunk, `0x0004` = compressed (reserved). |
| `10` | 4 | `UInt32` BE | `payloadLen` | Payload length in bytes (`0 ..< 8_388_608`, max 8 MiB per frame). |
| `14` | `payloadLen` | `[UInt8]` | `payload` | JSON UTF-8 or compact binary payload depending on `msgType`. |

Invalid `magic`, unsupported `version`, or `payloadLen > 8 MiB` immediately closes the connection with a protocol error.

### 5.2 Message Types

| Code | Name | Direction | Payload Encoding | Purpose |
| --- | --- | --- | --- | --- |
| `0x01` | `pairInit` | Phone -> Mac | JSON | Ephemeral pairing initiation with X25519 pubkey, nonce, and code HMAC. |
| `0x02` | `pairComplete` | Mac -> Phone | JSON | Pairing completion with Mac X25519 pubkey, nonce, proof, and sync port. |
| `0x10` | `hello` | Bidirectional | JSON | Session handshake: `peerID`, `displayName`, `deviceModel`, `protocolVersion`, `capabilities`, `latestChangeSeq`, `availableStorageBytes`. |
| `0x11` | `scopeGet` | Phone -> Mac | JSON | Requests current `SyncScopeConfiguration` and resolved manifest summary for this peer. |
| `0x12` | `scopeUpdate` | Phone -> Mac | JSON | Updates `SyncScopeConfiguration` (albums, artists, playlists, smart playlists, top-played/recent counts, space limit, AAC 256 transcode toggle, charging top-up flags). Mac replies with updated scope + estimated bytes. |
| `0x20` | `changeLogReq` | Phone -> Mac | JSON | Requests incremental `change_log` entries with `afterSeq: Int64` and `limit: Int`. |
| `0x21` | `changeLogResp` | Mac -> Phone | JSON | Returns ordered `[ChangeLogEntry]`, `latestSeq: Int64`, `hasMore: Bool`, and optional track/playlist descriptors for scoped items. |
| `0x22` | `mutationPush` | Phone -> Mac | JSON | Pushes a batch (`batchID: UUID`) of mobile play-count deltas, LWW rating/loved updates, playlist entry edits/tombstones, and mobile tag edits. |
| `0x23` | `mutationAck` | Mac -> Phone | JSON | Acknowledges `batchID`, `alreadyApplied: Bool`, `appliedCount: Int`, and updated server `latestSeq`. |
| `0x30` | `fileChunkReq` | Phone -> Mac | JSON | Requests a byte range for an audio file: `contentSHA256`, `byteOffset: Int64`, `maxLength: Int` (default 256 KiB - 1 MiB), `preferAAC256: Bool`. |
| `0x31` | `fileChunkResp` | Mac -> Phone | Binary | Compact binary envelope containing header metadata + raw audio bytes (zero base64 overhead). |
| `0x32` | `artworkReq` | Phone -> Mac | JSON | Requests deduplicated album artwork by `artworkSHA256: String` (fetched once per album, never per track). |
| `0x33` | `artworkResp` | Mac -> Phone | Binary | Compact binary envelope containing `artworkSHA256`, `mimeType`, `width`, `height`, and raw image bytes. |
| `0x40` | `storageFull` | Phone -> Mac | JSON | Graceful pause notification carrying `requiredBytes: Int64`, `availableBytes: Int64`, `shortfallBytes: Int64`, and `pausedContentSHA256: String?`. |
| `0x7F` | `error` | Bidirectional | JSON | Structured error carrying `code: SyncErrorCode`, `message: String`, `retryable: Bool`. |

### 5.3 Compact Binary Payload Layout for `fileChunkResp` (`0x31`) and `artworkResp` (`0x33`)

To sustain >= 80% of raw link throughput without base64 inflation, `fileChunkResp` and `artworkResp` use flag `0x0001` (binary payload):

**`fileChunkResp` payload**:
- `metaLen`: `UInt32` BE (byte length of UTF-8 JSON metadata header)
- `metaJSON`: `metaLen` bytes containing:
  ```json
  {
    "contentSHA256": "<hex>",
    "byteOffset": 0,
    "totalBytes": 34567890,
    "isEOF": false,
    "fileSHA256": "<hex-of-served-bytes>",
    "isTranscodedAAC256": false,
    "chunkSHA256": "<hex-of-this-chunk>"
  }
  ```
- `chunkBytes`: remaining `payloadLen - 4 - metaLen` raw audio bytes.

**`artworkResp` payload**:
- `metaLen`: `UInt32` BE
- `metaJSON`: `metaLen` bytes containing `{"artworkSHA256":"...","mimeType":"image/jpeg","width":1200,"height":1200,"byteCount":184320}`
- `imageBytes`: remaining `payloadLen - 4 - metaLen` raw image bytes.

---

## 6. Parallel Transport Abstraction (TCP Pool + QUIC)

`SonoKeepSync` abstracts bulk transfer transport behind a common interface supporting two modes:

1. **Multi-stream TCP Pool (`SyncParallelTCPPool`)**:
   - Control lane: 1 persistent TLS 1.2 PSK `NWConnection` carrying `hello`, `scope*`, `changeLog*`, `mutation*`, `artwork*`, and `storageFull`.
   - Data lanes: `1...8` parallel TLS 1.2 PSK `NWConnection` connections pulling independent tracks or byte-range chunks concurrently.
   - Default adaptive lane count: 4 lanes (configurable 1..8).
2. **QUIC Multiplexed Streams (`SyncQUICTransport`)**:
   - Built on `NWProtocolQUIC.Options(alpn: ["sonokeep-sync-v2"])` with `includePeerToPeer = true`.
   - Note on Apple `Network.framework` QUIC + TLS: QUIC mandates TLS 1.3 (`NWProtocolQUIC` enforces TLS 1.3 internally per RFC 9001), whereas raw TCP TLS-PSK uses TLS 1.2 PSK (`TLS_PSK_WITH_AES_256_GCM_SHA384` / `TLS_PSK_WITH_AES_128_GCM_SHA256`). When QUIC is benchmarked or enabled, `SyncTLSConfiguration.makeQUICParameters` configures `NWProtocolQUIC.Options` with application-level PSK mutual authentication on stream 0 (`hello` HMAC challenge/response derived from `peerPSK`) alongside QUIC's TLS 1.3 transport encryption.
3. **Empirical Selection (`SyncTransportBenchmark`)**:
   - Loopback benchmark helper measures sustained throughput (MB/s) for raw TCP baseline, TCP pool (`1, 2, 4, 8` lanes), and QUIC.
   - Transport selection targets >= 80% of raw link throughput on the tested link.

---

## 7. Resumability, Integrity, and Storage Protection

### 7.1 Staging & Byte-Exact Resume (`.skpart`)

1. Incoming files write to `<libraryStagingDir>/<contentSHA256>.skpart` (never directly to the final library path).
2. Before requesting chunks, `ResumableFileWriter` inspects `<contentSHA256>.skpart`:
   - If present and non-empty, its exact file size becomes the initial `byteOffset`.
   - If the remote `totalBytes` is smaller than the existing `.skpart` size (e.g., transcode mode switched), the stale `.skpart` is truncated and restarted from `0`.
3. Every received `fileChunkResp` is checked against:
   - Expected `byteOffset` (must match current writer offset).
   - `chunkSHA256` (SHA-256 of raw `chunkBytes`). Any mismatch rejects the chunk immediately without advancing the file offset and retries up to 3 times.
4. When `isEOF == true` and `currentOffset == totalBytes`:
   - `ResumableFileWriter` streams the complete `.skpart` file through `SHA256` and verifies it equals `fileSHA256` (which equals `contentSHA256` for originals, or the transcoded file's SHA-256 when `isTranscodedAAC256 == true`).
   - On mismatch: `.skpart` is removed and a `corruptedTransfer` error triggers a clean retry.
   - On match: atomic `FileManager.replaceItemAt` / `moveItem` moves the verified file into the final library location.

### 7.2 Deduplication

- Audio files are addressed by `contentSHA256`. If a track with the same `contentSHA256` already exists on the iPhone/iPad, its bytes are reused and zero audio chunks are transferred.
- Album artwork is addressed by `artworkSHA256`. Clients check local `artwork_cache` first and request each distinct `artworkSHA256` once per album, never once per song.

### 7.3 Graceful `storageFull` Pause

- Before creating or extending a `.skpart` file, the mobile client checks `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` (keeping a 250 MiB safety reserve).
- If `availableBytes < remainingFileBytes + safetyReserve`:
  - The `.skpart` file is flushed and preserved intact on disk (zero wasted transfer).
  - The phone sends `storageFull(requiredBytes, availableBytes, shortfallBytes, pausedContentSHA256)` to the Mac and pauses the sync queue cleanly.
  - Once the user frees space or lowers the scope, sync resumes at the exact saved byte offset.

### 7.4 Zero Silent Deletes

- Removing a track from a sync scope or removing a file on one device never silently deletes audio files on the other device.
- Deletions execute only when the track ID is present in an explicit user-confirmed consent set (`explicitlyConsentedDeletions`).

---

## 8. Two-Way Merge Semantics (`SyncMergeEngine`)

All merge rules are pure, deterministic, and shared identically between macOS and iOS in `Sources/SonoKeepCore/Sync/SyncMergeEngine.swift`.

### 8.1 Play Counts & Skip Counts (Idempotent Deltas)

- Each track stores `play_count_synced_baseline` per library state, and each `sync_peers` row stores `applied_batch_ids_json`.
- Mobile pushes `SyncPlayDeltaBatch(batchID: UUID, originDeviceID: String, entries: [SyncPlayCountDelta])`, where `playCountDelta = max(0, localPlayCount - syncedBaseline)` and `skipCountDelta = max(0, localSkipCount - syncedSkipBaseline)`.
- On receipt:
  1. If `appliedBatchIDs.contains(batchID)`: **no-op** (`alreadyApplied = true`), ensuring network retries never double-count plays.
  2. Otherwise: `track.playCount += max(0, entry.playCountDelta)`, `track.skipCount += max(0, entry.skipCountDelta)`, `track.lastPlayed = max(track.lastPlayed, entry.lastPlayed)`, and `batchID` is recorded atomically in `sync_peers.applied_batch_ids_json`.
- Both sides advance their watermark after `mutationAck`.

### 8.2 Ratings & Loved Flags (Last-Write-Wins)

- Each rating edit stamps `rating_updated_at` (monotonic UTC timestamp; if the local clock is behind or equal to the previous timestamp on the same device, the timestamp increments by `+0.001s`).
- Each loved toggle stamps `loved_updated_at` with the same monotonicity rule.
- On merge:
  - Strictly higher timestamp wins.
  - Equal timestamps break ties deterministically by lexicographical comparison of `originDeviceID` (`incoming.originDeviceID > localOriginDeviceID`).

### 8.3 Playlists (Entry-Level Merge with Tombstones)

- Playlist mutations never overwrite an entire playlist blindly.
- Each playlist entry carries `(entryID: UUID, trackID: UUID, orderKey: Double, addedAt: Date, updatedAt: Date, deletedAt: Date?)`.
- Merge rules per `entryID`:
  - Entry present on only one side and not tombstoned: preserved (concurrent additions from Mac and iOS both survive).
  - Entry present on both sides: entry with the newer `max(updatedAt, deletedAt ?? .distantPast)` wins. A deletion tombstone (`deletedAt != nil`) beats an older state, while a newer re-add/update beats an older tombstone.
  - Ordering: live (non-tombstoned) entries sort by `(orderKey ASC, addedAt ASC, entryID.uuidString ASC)`.
  - Playlist `name` and `description` merge via LWW using `metadataUpdatedAt`.

### 8.4 Mobile Tag Edits & Mac Write Policy

- When a user edits track metadata on iPhone/iPad, the mutation carries:
  - `editedFieldValues`: changed tag fields
  - `userEditedFields: Set<String>` (canonical `TrackMetadataField` raw values)
  - `tagsUpdatedAt: Date`
- When Mac receives a mobile tag edit:
  - Only fields listed in `incoming.userEditedFields` are modified.
  - Disjoint fields absent from `local.userEditedFields` are applied regardless of delivery order, while overlapping fields resolve via Last-Write-Wins timestamp (with deterministic `originDeviceID` tie-break) and full per-field LWW stamps are supported via `SyncMergeEngine.mergeTagEdits` / `SyncFieldLWWStamp`.
  - `merged.userEditedFields` unions applied fields and `tagsUpdatedAt` advances monotonically (`max`).
  - **Write Policy enforcement**:
    - If Mac's `AppPreferences.tagWritePolicy == .neverModifyFiles` (Read-Only Library mode): Mac updates SQLite ONLY (`shouldWriteToAudioFile = false`) and never touches audio files on disk.
    - If Mac's `AppPreferences.tagWritePolicy == .canWriteTags` (Safe Tag Writing mode): Mac updates SQLite AND returns `shouldWriteToAudioFile = true` with the exact changed field set so Mac's `SafeTagWriter` writes them atomically with undo snapshots (and clears disk-written fields from `userEditedFields` after disk commit).

---

## 9. Supported Formats on iPhone & iPad

| Category | Formats | Extensions | Mobile Sync Behavior |
| --- | --- | --- | --- |
| Lossless PCM (native / in-process) | FLAC, ALAC, WAV, AIFF, WavPack, Monkey's Audio (APE) | `.flac`, `.alac`, `.m4a`, `.wav`, `.aif`, `.aiff`, `.wv`, `.ape` | Synced original bit-exact, or optionally transcoded to AAC 256 kbps when `saveSpaceTranscodeAAC256` is enabled. |
| Lossy (native / in-process) | AAC, MP3, Ogg Vorbis, Opus | `.aac`, `.m4a`, `.mp3`, `.ogg`, `.oga`, `.opus` | Synced original as-is. |
| Unsupported on iOS/iPadOS | DSD (DSF, DFF), WMA | `.dsf`, `.dff`, `.wma` | Explicitly skipped with a clear one-line user notice; never silently dropped or transferred as unplayable files. |
