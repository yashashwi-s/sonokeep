import CryptoKit
import Foundation
import SonoKeepCore

/// Binary raw-frame inspector and verified byte-preserving writer for SonoKeep (C3, all free).
///
/// Design invariants:
/// - Always inspects actual raw container bytes directly from disk (never reconstructed from `Track`).
/// - Preserves duplicate occurrences in order with 1-based `occurrenceIndex` and `duplicateCount`.
/// - Strictly Read-Only for offline files, CUE sub-tracks, Read-Only Library Mode, non-round-trip formats,
///   and any exotic/malformed container layouts (multiple FLAC Vorbis blocks, truncated entries, stacked ID3v2
///   headers, global/per-frame ID3 unsynchronisation/compression/encryption/extended headers/footers).
/// - Safe Tag Writing raw edits support clean FLAC Vorbis Comments (`vorbisFLAC`) and MP3 ID3v2.3 / ID3v2.4
///   (`id3v23`, `id3v24`), preserving exact key casing of untouched Vorbis keys, exact untouched metadata blocks
///   and opaque frames (`APIC`, `PRIV`, `GEOB`, `UFID`, `PICTURE`, etc.), exact ID3 revision & padding, and exact
///   audio payload SHA-256 byte-for-byte, backed by a verified `SafeTagWriter` rollback snapshot and strict
///   ordered post-write read-back verification.
public enum RawTagInspectorCodec {

    public struct RawTagWriteResult: Sendable {
        public var transaction: TagEditTransaction
        public var updatedReport: RawTagInspectionReport
        public var reloadedTrack: Track
        public var reloadedArtworks: [EmbeddedArtwork]

        public init(
            transaction: TagEditTransaction,
            updatedReport: RawTagInspectionReport,
            reloadedTrack: Track,
            reloadedArtworks: [EmbeddedArtwork]
        ) {
            self.transaction = transaction
            self.updatedReport = updatedReport
            self.reloadedTrack = reloadedTrack
            self.reloadedArtworks = reloadedArtworks
        }
    }

    private struct ParsedContainerInspection {
        var kind: RawTagContainerKind
        var summary: String
        var frames: [RawTagInspectorFrame]
        var unsupportedWriteReason: String?
        var flacVorbisCommentInsertionFrameIndex: Int? = nil
    }

    // MARK: - Public Raw Inspection

    public static func inspect(
        url: URL,
        isOffline: Bool = false,
        cueSheetPath: String? = nil,
        policy: TagWritePolicy = .neverModifyFiles
    ) -> RawTagInspectionReport {
        if let cue = cueSheetPath, !cue.isEmpty {
            return RawTagInspectionReport(
                filePath: url.path,
                containerKind: .unsupported,
                containerSummary: "CUE Sheet Sub-Track",
                frames: [],
                canEditInSafeMode: false,
                readOnlyReason: "CUE sub-tracks share a single backing audio file on disk; raw tag editing is disabled to protect the album image."
            )
        }

        let fm = FileManager.default
        if isOffline || !fm.fileExists(atPath: url.path) {
            return RawTagInspectionReport(
                filePath: url.path,
                containerKind: .unsupported,
                containerSummary: "Offline File",
                frames: [],
                canEditInSafeMode: false,
                readOnlyReason: "File is offline or unavailable at this path. Connect the volume or relocate the file to inspect raw frames."
            )
        }

        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return RawTagInspectionReport(
                filePath: url.path,
                containerKind: .unsupported,
                containerSummary: "Unreadable File",
                frames: [],
                canEditInSafeMode: false,
                readOnlyReason: "Could not read raw bytes from disk."
            )
        }

        let format = MetadataIO.detectFormat(data: data, fileExtension: url.pathExtension)
        let parsed: ParsedContainerInspection

        switch format {
        case .flac:
            parsed = inspectFLAC(data: data)
        case .mp3:
            parsed = inspectMP3(data: data)
        case .aac, .alac:
            parsed = inspectMP4(data: data)
        case .ogg, .opus:
            parsed = inspectOgg(data: data)
        case .wavpack, .ape:
            parsed = inspectAPEv2(data: data)
        case .wav, .aiff, .dsf:
            parsed = inspectRIFFOrDSF(data: data, format: format)
        case .dff, .wma, .unknown:
            parsed = ParsedContainerInspection(
                kind: .unsupported,
                summary: "\(format.displayName) (No Raw Frame Parser)",
                frames: [],
                unsupportedWriteReason: "\(format.displayName) has no verified raw frame writer."
            )
        }

        let supportsWrite = parsed.kind.supportsSafeRawRoundTrip && parsed.unsupportedWriteReason == nil
        let canEdit = (policy == .canWriteTags) && supportsWrite
        let readOnlyReason: String?
        if policy != .canWriteTags {
            readOnlyReason = "Read-Only Library Mode is active. Enable Safe Tag Writing in Settings to edit raw frames."
        } else if let structureReason = parsed.unsupportedWriteReason {
            readOnlyReason = structureReason
        } else if !parsed.kind.supportsSafeRawRoundTrip {
            readOnlyReason = "\(parsed.kind.displayName) containers are inspectable read-only in this build. Byte-preserving raw editing is verified for FLAC Vorbis Comments and MP3 ID3v2.3/v2.4."
        } else {
            readOnlyReason = nil
        }

        let finalizedFrames = parsed.frames.map { frame -> RawTagInspectorFrame in
            var copy = frame
            if !canEdit {
                copy.isEditable = false
                if copy.editRestrictionReason == nil {
                    copy.editRestrictionReason = readOnlyReason
                }
            }
            return copy
        }

        return RawTagInspectionReport(
            filePath: url.path,
            containerKind: parsed.kind,
            containerSummary: parsed.summary,
            frames: finalizedFrames,
            canEditInSafeMode: canEdit,
            readOnlyReason: readOnlyReason,
            flacVorbisCommentInsertionFrameIndex: parsed.flacVorbisCommentInsertionFrameIndex
        )
    }

    // MARK: - Public Verified Safe Raw Editing

    /// Optional deterministic test hook to simulate a post-write verification failure and verify honest rollback reporting.
    public nonisolated(unsafe) static var simulatePostWriteVerificationFailureForTesting: Bool = false

    /// Maps raw container frame edits to corresponding high-level `TrackMetadataField` keys so unrelated
    /// library-only overrides (such as read-only comments, lyrics, or artwork) stay intact across disk re-reads.
    public static func affectedMetadataFields(for changes: [RawTagStagedChange]) -> Set<TrackMetadataField> {
        var result = Set<TrackMetadataField>()
        for change in changes {
            let key = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            switch key {
            case "TITLE", "TIT2":
                result.insert(.title)
            case "ARTIST", "TPE1":
                result.insert(.artist); result.insert(.artists)
            case "ALBUMARTIST", "ALBUM ARTIST", "TPE2":
                result.insert(.albumArtist); result.insert(.albumArtists)
            case "ALBUM", "TALB":
                result.insert(.album)
            case "COMPOSER", "TCOM":
                result.insert(.composer)
            case "CONDUCTOR", "TPE3":
                result.insert(.conductor)
            case "ORCHESTRA", "ENSEMBLE":
                result.insert(.orchestra)
            case "WORK":
                result.insert(.work)
            case "MOVEMENT", "MOVEMENTNAME", "MVNM":
                result.insert(.movement)
            case "MOVEMENTNUMBER", "MVIN":
                result.insert(.movementNumber)
            case "MOVEMENTTOTAL":
                result.insert(.movementTotal)
            case "GENRE", "TCON":
                result.insert(.genre); result.insert(.genres)
            case "DATE", "YEAR", "TDRC", "TYER":
                result.insert(.year); result.insert(.releaseDate)
            case "ORIGINALDATE", "ORIGINALYEAR", "TDOR", "TORY":
                result.insert(.originalYear)
            case "TRACKNUMBER", "TRACK", "TRCK":
                result.insert(.trackNumber); result.insert(.trackTotal)
            case "TRACKTOTAL", "TOTALTRACKS":
                result.insert(.trackTotal)
            case "DISCNUMBER", "DISC", "TPOS":
                result.insert(.discNumber); result.insert(.discTotal)
            case "DISCTOTAL", "TOTALDISCS":
                result.insert(.discTotal)
            case "COMMENT", "DESCRIPTION", "COMM":
                result.insert(.comment)
            case "BPM", "TBPM":
                result.insert(.bpm)
            case "GROUPING", "CONTENTGROUP", "TIT1":
                result.insert(.grouping)
            case "LYRICS", "UNSYNCEDLYRICS", "USLT":
                result.insert(.lyrics)
            case "COPYRIGHT", "TCOP":
                result.insert(.copyright)
            case "ISRC", "TSRC":
                result.insert(.isrc)
            case "BARCODE", "UPC", "EAN":
                result.insert(.barcode)
            case "CATALOGNUMBER", "CATALOG":
                result.insert(.catalogNumber)
            case "LABEL", "ORGANIZATION", "PUBLISHER", "TPUB":
                result.insert(.recordLabel)
            case "INITIALKEY", "KEY", "TKEY":
                result.insert(.musicalKey)
            case "COMPILATION", "TCMP":
                result.insert(.isCompilation)
            case "TITLESORT", "TSOT":
                result.insert(.sortTitle)
            case "ARTISTSORT", "TSOP":
                result.insert(.sortArtist)
            case "ALBUMSORT", "TSOA":
                result.insert(.sortAlbum)
            case "ALBUMARTISTSORT", "TSO2":
                result.insert(.sortAlbumArtist)
            case "COMPOSERSORT", "TSOC":
                result.insert(.sortComposer)
            case "PERFORMER", "TIPL", "TMCL":
                result.insert(.performers)
            case "MOOD", "TMOO":
                result.insert(.moods)
            case "STYLE":
                result.insert(.styles)
            case "MUSICBRAINZ_TRACKID":
                result.insert(.musicBrainzTrackID)
            case "MUSICBRAINZ_ALBUMID":
                result.insert(.musicBrainzReleaseID)
            case "MUSICBRAINZ_ARTISTID":
                result.insert(.musicBrainzArtistID)
            case "DISCOGS_RELEASE_ID":
                result.insert(.discogsReleaseID)
            case "RELEASETYPE", "MUSICBRAINZ_ALBUMTYPE":
                result.insert(.albumType)
            default:
                // H4: Do NOT clear the entire `.customTags` category for ReplayGain, TXXX, or custom Vorbis keys;
                // those are reconciled per individual key via `affectedCustomFieldKeys(for:)`.
                break
            }
        }
        return result
    }

    /// Returns ONLY the individual custom-field keys directly modified by raw-tag changes
    /// (excluding ReplayGain and standard mapped fields) so unrelated library-only `customFields` stay intact (H4).
    public static func affectedCustomFieldKeys(for changes: [RawTagStagedChange]) -> Set<String> {
        let standardIDs: Set<String> = [
            "TITLE", "TIT2", "ARTIST", "TPE1", "ALBUMARTIST", "ALBUM ARTIST", "TPE2", "ALBUM", "TALB",
            "COMPOSER", "TCOM", "CONDUCTOR", "TPE3", "ORCHESTRA", "ENSEMBLE", "WORK", "MOVEMENT",
            "MOVEMENTNAME", "MVNM", "MOVEMENTNUMBER", "MVIN", "MOVEMENTTOTAL", "GENRE", "TCON",
            "DATE", "YEAR", "TDRC", "TYER", "ORIGINALDATE", "ORIGINALYEAR", "TDOR", "TORY",
            "TRACKNUMBER", "TRACK", "TRCK", "TRACKTOTAL", "TOTALTRACKS", "DISCNUMBER", "DISC", "TPOS",
            "DISCTOTAL", "TOTALDISCS", "COMMENT", "DESCRIPTION", "COMM", "BPM", "TBPM", "GROUPING",
            "CONTENTGROUP", "TIT1", "LYRICS", "UNSYNCEDLYRICS", "USLT", "COPYRIGHT", "TCOP", "ISRC",
            "TSRC", "BARCODE", "UPC", "EAN", "CATALOGNUMBER", "CATALOG", "LABEL", "ORGANIZATION",
            "PUBLISHER", "TPUB", "INITIALKEY", "KEY", "TKEY", "COMPILATION", "TCMP", "TITLESORT", "TSOT",
            "ARTISTSORT", "TSOP", "ALBUMSORT", "TSOA", "ALBUMARTISTSORT", "TSO2", "COMPOSERSORT", "TSOC",
            "PERFORMER", "TIPL", "TMCL", "MOOD", "TMOO", "STYLE", "MUSICBRAINZ_TRACKID",
            "MUSICBRAINZ_ALBUMID", "MUSICBRAINZ_ARTISTID", "DISCOGS_RELEASE_ID", "RELEASETYPE",
            "MUSICBRAINZ_ALBUMTYPE",
            "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_ALBUM_PEAK",
            "REPLAYGAIN_REFERENCE_LOUDNESS", "PICTURE", "APIC", "PRIV"
        ]
        var customKeys = Set<String>()
        for change in changes {
            let rawID = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = rawID.uppercased()
            if upper == "TXXX" {
                if let desc = change.descriptionKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !desc.isEmpty,
                   !standardIDs.contains(desc.uppercased()) {
                    customKeys.insert(desc)
                }
            } else if !rawID.isEmpty && !standardIDs.contains(upper) {
                customKeys.insert(rawID)
            }
        }
        return customKeys
    }

    /// Applies staged raw-frame changes in Safe Tag Writing mode with pre-commit `beforeValue` verification,
    /// validated rollback snapshot, strict byte-preserving rewrite, atomic replacement, ordered read-back +
    /// opaque frame SHA-256 + audio SHA-256 verification, and honest rollback reporting on any error.
    public static func applySafeChanges(
        to track: Track,
        changes: [RawTagStagedChange],
        safeTagWriter: SafeTagWriter,
        policy: TagWritePolicy,
        operationName: String = "Raw Tag Edit",
        transactionID: UUID = UUID()
    ) throws -> RawTagWriteResult {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Raw tag editing requires Safe Tag Writing mode.")
        }
        guard !track.isOffline else {
            throw SonoKeepError.fileNotFound("Track '\(track.displayTitle)' is offline and cannot be edited on disk.")
        }
        guard track.cueSheetPath == nil && track.cueTrackNumber == nil else {
            throw SonoKeepError.readOnlyPolicyViolation("CUE sub-tracks cannot be raw-edited on disk.")
        }
        guard !changes.isEmpty else {
            throw SonoKeepError.tagWriteFailure("No raw tag changes were staged.")
        }

        let url = URL(fileURLWithPath: track.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        let preReport = inspect(url: url, isOffline: track.isOffline, cueSheetPath: track.cueSheetPath, policy: policy)
        guard preReport.canEditInSafeMode else {
            throw SonoKeepError.tagWriteFailure(preReport.readOnlyReason ?? "Raw editing is not supported for this container.")
        }

        // H5: Verify every staged modify/delete still matches the exact frame value reviewed by the user on disk
        for change in changes where change.kind == .modify || change.kind == .delete {
            let normID = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let liveFrame = preReport.frames.first(where: {
                $0.frameIdentifier.uppercased() == normID && $0.occurrenceIndex == change.occurrenceIndex
            }) else {
                throw SonoKeepError.tagWriteFailure(
                    "File changed on disk since inspection: \(change.frameIdentifier) (#\(change.occurrenceIndex)) no longer exists."
                )
            }
            if let expectedBefore = change.beforeValue, liveFrame.rawValue != expectedBefore {
                throw SonoKeepError.tagWriteFailure(
                    "File changed on disk since inspection: \(change.frameIdentifier) (#\(change.occurrenceIndex)) value no longer matches the reviewed before-value."
                )
            }
            if let expectedDesc = change.descriptionKey,
               let liveDesc = liveFrame.descriptionKey,
               liveDesc != expectedDesc {
                throw SonoKeepError.tagWriteFailure(
                    "File changed on disk since inspection: \(change.frameIdentifier) (#\(change.occurrenceIndex)) description no longer matches."
                )
            }
        }

        // Capture pre-write untouched audio payload SHA-256 so verification proves zero audio corruption
        let originalData = try Data(contentsOf: url)
        let preAudioHash = try audioPayloadSHA256(data: originalData, containerKind: preReport.containerKind)

        // 1. Validate & persist rollback snapshot BEFORE modifying any bytes on disk
        let snapshot = try safeTagWriter.captureValidatedRollbackSnapshot(
            for: track,
            policy: policy,
            operationName: operationName,
            transactionID: transactionID
        )
        let transaction = TagEditTransaction(
            id: transactionID,
            operationName: operationName,
            createdAt: Date(),
            snapshots: [snapshot],
            fileMoves: [],
            isRestored: false,
            writePolicyAtCommit: policy,
            modifiedFilesOnDisk: true
        )
        try safeTagWriter.persistTransactionManifest(transaction)

        // 2. Rewrite container bytes preserving untouched blocks, opaque frames, key casing, and audio payload verbatim
        let updatedData: Data
        switch preReport.containerKind {
        case .vorbisFLAC:
            updatedData = try rewriteFLACRawComments(originalData: originalData, changes: changes)
        case .id3v23:
            updatedData = try rewriteMP3ID3v2RawFrames(originalData: originalData, targetMajorVersion: 3, changes: changes)
        case .id3v24:
            updatedData = try rewriteMP3ID3v2RawFrames(originalData: originalData, targetMajorVersion: 4, changes: changes)
        default:
            throw SonoKeepError.tagWriteFailure("Byte-preserving raw edits are only supported for FLAC and MP3 ID3v2.3/v2.4.")
        }

        // 3. Atomic write + strict ordered raw read-back & audio SHA-256 verification
        try SafeTagWriter.atomicReplace(at: url, with: updatedData)

        do {
            if simulatePostWriteVerificationFailureForTesting {
                throw SonoKeepError.tagWriteFailure("Simulated post-write verification failure.")
            }
            let writtenData = try Data(contentsOf: url)
            let postAudioHash = try audioPayloadSHA256(data: writtenData, containerKind: preReport.containerKind)
            guard postAudioHash == preAudioHash else {
                throw SonoKeepError.tagWriteFailure("Post-write audio payload checksum mismatch.")
            }
            let verifiedReport = inspect(url: url, isOffline: false, cueSheetPath: nil, policy: policy)
            try verifyAppliedChangesStrictly(changes: changes, before: preReport, after: verifiedReport)
            let (reloaded, reloadedArtworks) = try MetadataIO.readTrack(at: url, sourceID: track.sourceID)
            var finalTrack = reloaded
            finalTrack.id = track.id
            _ = safeTagWriter.pruneSnapshots(excludingTransactionID: transactionID)
            return RawTagWriteResult(
                transaction: transaction,
                updatedReport: verifiedReport,
                reloadedTrack: finalTrack,
                reloadedArtworks: reloadedArtworks
            )
        } catch {
            // H3: Catch ONLY errors thrown by the rollback restore operation itself,
            // then construct & throw the honest final error OUTSIDE that catch!
            let rollbackOutcome: Result<[String], Error>
            do {
                let restoreResult = try safeTagWriter.restoreTransactionCollectingErrors(transaction, policy: policy)
                rollbackOutcome = .success(restoreResult.errors)
            } catch let rollbackError {
                rollbackOutcome = .failure(rollbackError)
            }

            switch rollbackOutcome {
            case .success(let errors) where errors.isEmpty:
                throw SonoKeepError.tagWriteFailure(
                    "Post-write raw tag verification failed and the file was rolled back cleanly: \(error.localizedDescription)"
                )
            case .success(let errors):
                throw SonoKeepError.tagWriteFailure(
                    "Post-write raw tag verification failed (\(error.localizedDescription)) AND rollback reported errors: \(errors.joined(separator: "; "))"
                )
            case .failure(let rollbackError):
                throw SonoKeepError.tagWriteFailure(
                    "Post-write raw tag verification failed (\(error.localizedDescription)) AND rollback failed: \(rollbackError.localizedDescription)"
                )
            }
        }
    }

    private static func audioPayloadSHA256(data: Data, containerKind: RawTagContainerKind) throws -> String {
        switch containerKind {
        case .vorbisFLAC:
            let audioStart = try FLACVorbisCodec.locateAudioStartOffset(in: data)
            let slice = audioStart < data.count ? data[audioStart..<data.count] : Data()
            return SHA256.hash(data: slice).map { String(format: "%02x", $0) }.joined()
        case .id3v23, .id3v24:
            let (leadEnd, trailStart) = ID3TagCodec.locateMP3TagRegions(in: data)
            let slice = leadEnd < trailStart ? data[leadEnd..<trailStart] : Data()
            return SHA256.hash(data: slice).map { String(format: "%02x", $0) }.joined()
        default:
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    // MARK: - FLAC Raw Inspection & Byte-Preserving Rewrite

    private struct FLACMetadataBlock {
        let blockType: UInt8
        let payload: Data
    }

    private struct VorbisCommentEntry {
        let rawKey: String // Exact original casing preserved on rewrite!
        var normalizedKey: String { rawKey.uppercased() }
        let value: String
        let rawByteCount: Int
        let hasEquals: Bool
    }

    private static func parseFLACBlocks(data: Data) -> (blocks: [FLACMetadataBlock], audioStart: Int)? {
        guard data.count >= 8,
              data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43 else { // "fLaC"
            return nil
        }
        var pos = 4
        var blocks: [FLACMetadataBlock] = []
        while pos + 4 <= data.count {
            let header = data[pos]
            let isLast = (header & 0x80) != 0
            let blockType = header & 0x7F
            let length = (Int(data[pos + 1]) << 16) | (Int(data[pos + 2]) << 8) | Int(data[pos + 3])
            pos += 4
            guard pos + length <= data.count else { return nil }
            let payload = Data(data[pos..<(pos + length)])
            blocks.append(FLACMetadataBlock(blockType: blockType, payload: payload))
            pos += length
            if isLast {
                return (blocks, pos)
            }
        }
        return nil
    }

    private static func parseVorbisCommentEntries(payload: Data) -> (vendor: String, entries: [VorbisCommentEntry], isStrictlyWellFormed: Bool)? {
        var reader = BinaryReader(data: payload)
        guard let vendorLenU32 = try? reader.readUInt32LE() else { return nil }
        let vendorLen = Int(vendorLenU32)
        guard vendorLen <= reader.remaining,
              let vendorBytes = try? reader.readBytes(vendorLen),
              let countU32 = try? reader.readUInt32LE() else { return nil }
        var strict = true
        let vendor: String
        if let validVendor = String(bytes: vendorBytes, encoding: .utf8) {
            vendor = validVendor
        } else {
            strict = false
            vendor = String(decoding: vendorBytes, as: UTF8.self)
        }
        let count = Int(countU32)
        guard count < 100_000 else { return nil }

        var entries: [VorbisCommentEntry] = []
        entries.reserveCapacity(count)
        for _ in 0..<count {
            guard let itemLenU32 = try? reader.readUInt32LE() else {
                strict = false
                break
            }
            let itemLen = Int(itemLenU32)
            guard itemLen <= reader.remaining,
                  let rawBytes = try? reader.readBytes(itemLen) else {
                strict = false
                break
            }
            // M5: Strictly reject non-UTF-8 Vorbis comments for write safety (display lossily in read-only mode)
            let text: String
            if let validText = String(bytes: rawBytes, encoding: .utf8) {
                text = validText
            } else {
                strict = false
                text = String(decoding: rawBytes, as: UTF8.self)
            }
            if let eqIdx = text.firstIndex(of: "=") {
                let rawKey = String(text[..<eqIdx])
                let value = String(text[text.index(after: eqIdx)...])
                entries.append(VorbisCommentEntry(rawKey: rawKey, value: value, rawByteCount: itemLen, hasEquals: true))
            } else {
                strict = false
                entries.append(VorbisCommentEntry(rawKey: text, value: "", rawByteCount: itemLen, hasEquals: false))
            }
        }
        // Reject trailing unparsed bytes or entry count mismatch for strict safe-write eligibility
        if entries.count != count || reader.remaining != 0 {
            strict = false
        }
        return (vendor, entries, strict)
    }

    private static func inspectFLAC(data: Data) -> ParsedContainerInspection {
        guard let parsed = parseFLACBlocks(data: data) else {
            return ParsedContainerInspection(
                kind: .unsupported,
                summary: "FLAC (Unreadable Header)",
                frames: [],
                unsupportedWriteReason: "FLAC metadata block table is unreadable or truncated; raw editing is disabled."
            )
        }
        var rawFrames: [RawTagInspectorFrame] = []
        var vendorLabel = "FLAC Vorbis Comment"
        var vcBlockCount = 0
        var vcInsertionFrameIndex: Int? = nil
        var writeBlockReason: String? = nil

        for block in parsed.blocks {
            if block.blockType == 4 { // VORBIS_COMMENT
                vcBlockCount += 1
                if vcBlockCount > 1 {
                    writeBlockReason = "File contains multiple FLAC VORBIS_COMMENT blocks; raw editing is disabled to preserve block structure."
                }
                if let vc = parseVorbisCommentEntries(payload: block.payload) {
                    if !vc.isStrictlyWellFormed {
                        writeBlockReason = "FLAC VORBIS_COMMENT block contains malformed or truncated comment entries; raw editing is disabled for safety."
                    }
                    if vcBlockCount == 1 && !vc.vendor.isEmpty {
                        vendorLabel = "FLAC Vorbis Comment (\(vc.vendor))"
                    }
                    let totals = Dictionary(grouping: vc.entries, by: { $0.normalizedKey }).mapValues(\.count)
                    var seenCounts: [String: Int] = [:]
                    for entry in vc.entries {
                        let occ = (seenCounts[entry.normalizedKey] ?? 0) + 1
                        seenCounts[entry.normalizedKey] = occ
                        rawFrames.append(
                            RawTagInspectorFrame(
                                container: .vorbisFLAC,
                                containerVersionLabel: "Vorbis Comment",
                                frameIdentifier: entry.rawKey,
                                meaning: vorbisMeaning(for: entry.normalizedKey),
                                occurrenceIndex: occ,
                                duplicateCount: totals[entry.normalizedKey] ?? 1,
                                rawValue: entry.value,
                                encodingLabel: "UTF-8",
                                binaryPayloadByteCount: entry.rawByteCount,
                                isBinaryOpaque: false,
                                isEditable: writeBlockReason == nil
                            )
                        )
                    }
                    // M5: Record exact end-of-VORBIS_COMMENT position even if 0 comments exist (e.g., PICTURE followed by empty VC block!)
                    if vcBlockCount == 1 {
                        vcInsertionFrameIndex = rawFrames.count
                    }
                } else {
                    writeBlockReason = "FLAC VORBIS_COMMENT block could not be parsed cleanly; raw editing is disabled."
                }
            } else if block.blockType == 6 { // PICTURE
                let summary = summarizeFLACPictureBlock(block.payload)
                let picSHA = SHA256.hash(data: block.payload).map { String(format: "%02x", $0) }.joined()
                rawFrames.append(
                    RawTagInspectorFrame(
                        container: .vorbisFLAC,
                        containerVersionLabel: "FLAC Metadata Block",
                        frameIdentifier: "PICTURE",
                        meaning: "Embedded Cover Artwork",
                        occurrenceIndex: 1,
                        duplicateCount: 1,
                        rawValue: summary,
                        encodingLabel: "Binary",
                        binaryPayloadByteCount: block.payload.count,
                        binarySHA256: picSHA,
                        isBinaryOpaque: true,
                        isEditable: false,
                        editRestrictionReason: "Binary artwork blocks are preserved verbatim; edit artwork from the Artwork tab."
                    )
                )
            }
        }

        let pictureCount = rawFrames.filter { $0.frameIdentifier == "PICTURE" }.count
        if pictureCount > 1 {
            var picIdx = 0
            for i in rawFrames.indices where rawFrames[i].frameIdentifier == "PICTURE" {
                picIdx += 1
                rawFrames[i].occurrenceIndex = picIdx
                rawFrames[i].duplicateCount = pictureCount
            }
        }

        return ParsedContainerInspection(
            kind: .vorbisFLAC,
            summary: vendorLabel,
            frames: rawFrames,
            unsupportedWriteReason: writeBlockReason,
            // If no VORBIS_COMMENT block existed, rewrite inserts one right after STREAMINFO (index 0 in frames).
            flacVorbisCommentInsertionFrameIndex: vcInsertionFrameIndex ?? 0
        )
    }

    private static func rewriteFLACRawComments(originalData: Data, changes: [RawTagStagedChange]) throws -> Data {
        guard let parsed = parseFLACBlocks(data: originalData) else {
            throw SonoKeepError.tagWriteFailure("Invalid FLAC header structure.")
        }
        let vcBlocks = parsed.blocks.filter { $0.blockType == 4 }
        guard vcBlocks.count <= 1 else {
            throw SonoKeepError.tagWriteFailure("FLAC contains multiple VORBIS_COMMENT blocks; raw write refused.")
        }

        var vendor = VorbisCommentCodec.defaultVendor
        struct IndexedEntry {
            let origNormalizedKey: String
            let origOccurrence: Int
            var rawKey: String // Exact original casing preserved for untouched & modified entries!
            var value: String
            var isDeleted: Bool = false
        }
        var indexed: [IndexedEntry] = []
        if let vcBlock = vcBlocks.first {
            guard let vc = parseVorbisCommentEntries(payload: vcBlock.payload), vc.isStrictlyWellFormed else {
                throw SonoKeepError.tagWriteFailure("FLAC VORBIS_COMMENT block is malformed; raw write refused to avoid data loss.")
            }
            if !vc.vendor.isEmpty { vendor = vc.vendor }
            var seen: [String: Int] = [:]
            for entry in vc.entries {
                let occ = (seen[entry.normalizedKey] ?? 0) + 1
                seen[entry.normalizedKey] = occ
                indexed.append(IndexedEntry(origNormalizedKey: entry.normalizedKey, origOccurrence: occ, rawKey: entry.rawKey, value: entry.value))
            }
        }

        var addedEntries: [(rawKey: String, value: String)] = []
        for change in changes {
            let rawInputKey = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let normKey = rawInputKey.uppercased()
            guard !rawInputKey.isEmpty, !rawInputKey.contains("="), normKey != "PICTURE" else {
                throw SonoKeepError.tagWriteFailure("Invalid Vorbis Comment field name '\(change.frameIdentifier)'.")
            }
            switch change.kind {
            case .modify:
                guard let idx = indexed.firstIndex(where: { !$0.isDeleted && $0.origNormalizedKey == normKey && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Could not locate \(rawInputKey) (#\(change.occurrenceIndex)) to modify.")
                }
                indexed[idx].value = change.afterValue ?? ""
            case .delete:
                guard let idx = indexed.firstIndex(where: { !$0.isDeleted && $0.origNormalizedKey == normKey && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Could not locate \(rawInputKey) (#\(change.occurrenceIndex)) to delete.")
                }
                indexed[idx].isDeleted = true
            case .add:
                addedEntries.append((rawInputKey, change.afterValue ?? ""))
            }
        }
        let entries: [(rawKey: String, value: String)] = indexed.filter { !$0.isDeleted }.map { ($0.rawKey, $0.value) } + addedEntries

        // Rebuild VORBIS_COMMENT block payload preserving exact vendor & exact untouched key casing
        var vcPayload = Data()
        let vendorBytes = Data(vendor.utf8)
        vcPayload.append(BinaryEncode.uint32LE(UInt32(vendorBytes.count)))
        vcPayload.append(vendorBytes)
        vcPayload.append(BinaryEncode.uint32LE(UInt32(entries.count)))
        for entry in entries {
            let lineBytes = Data("\(entry.rawKey)=\(entry.value)".utf8)
            vcPayload.append(BinaryEncode.uint32LE(UInt32(lineBytes.count)))
            vcPayload.append(lineBytes)
        }

        // Preserve every non-VORBIS_COMMENT block (STREAMINFO, SEEKTABLE, APPLICATION, CUESHEET, PICTURE, PADDING) verbatim!
        var rebuiltBlocks: [FLACMetadataBlock] = []
        var insertedVC = false
        for block in parsed.blocks {
            if block.blockType == 4 {
                if !insertedVC {
                    rebuiltBlocks.append(FLACMetadataBlock(blockType: 4, payload: vcPayload))
                    insertedVC = true
                }
            } else {
                rebuiltBlocks.append(block)
            }
        }
        if !insertedVC {
            let insertIndex = rebuiltBlocks.isEmpty ? 0 : 1
            rebuiltBlocks.insert(FLACMetadataBlock(blockType: 4, payload: vcPayload), at: insertIndex)
        }

        var out = Data("fLaC".utf8)
        for (idx, block) in rebuiltBlocks.enumerated() {
            let isLast = (idx == rebuiltBlocks.count - 1)
            let headerByte: UInt8 = (isLast ? 0x80 : 0x00) | (block.blockType & 0x7F)
            let len = block.payload.count
            guard len <= 0xFFFFFF else {
                throw SonoKeepError.tagWriteFailure("FLAC metadata block exceeds 16 MB limit.")
            }
            out.append(headerByte)
            out.append(UInt8((len >> 16) & 0xFF))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
            out.append(block.payload)
        }
        out.append(originalData[parsed.audioStart..<originalData.count])
        return out
    }

    // MARK: - MP3 ID3v2 Raw Inspection & Strict Byte-Preserving Rewrite

    private struct RawID3FrameBlock {
        let id: String
        let flags: UInt16
        let payload: Data
        let majorVersion: UInt8
    }

    private struct ParsedID3v2Tag {
        let majorVersion: UInt8
        let revision: UInt8
        let headerFlags: UInt8
        let tagRange: Range<Int>
        let paddingByteCount: Int
        let frames: [RawID3FrameBlock]
        let unsafeWriteReason: String?
    }

    private static func parseID3v2RawTag(data: Data) -> ParsedID3v2Tag? {
        guard data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { // "ID3"
            return nil
        }
        let major = data[3]
        let rev = data[4]
        let flags = data[5]
        let syncSize = ((UInt32(data[6]) & 0x7F) << 21)
            | ((UInt32(data[7]) & 0x7F) << 14)
            | ((UInt32(data[8]) & 0x7F) << 7)
            | (UInt32(data[9]) & 0x7F)
        let hasFooter = (flags & 0x10) != 0
        let declaredTagEnd = 10 + Int(syncSize) + (hasFooter ? 10 : 0)
        let tagEnd = min(data.count, declaredTagEnd)
        let bodyEnd = min(data.count, 10 + Int(syncSize))

        var unsafeReason: String? = nil
        if declaredTagEnd > data.count {
            unsafeReason = "ID3v2 header size exceeds file length; raw editing is disabled for safety."
        }
        // Reject stacked leading ID3v2 tags from raw writes
        if unsafeReason == nil, tagEnd + 3 <= data.count,
           data[tagEnd] == 0x49, data[tagEnd + 1] == 0x44, data[tagEnd + 2] == 0x33 {
            unsafeReason = "File contains stacked ID3v2 headers; raw editing is disabled to preserve secondary headers."
        }
        // Reject unsupported global ID3v2 header flags (unsync, extended header, experimental, footer)
        if unsafeReason == nil && flags != 0 {
            unsafeReason = "ID3v2 header uses extended/unsynchronised/footer flags (0x\(String(format: "%02X", flags))); raw editing is disabled to preserve original flag structure."
        }

        var bodyData = Data(data[10..<bodyEnd])
        let unsyncAll = (flags & 0x80) != 0
        if unsyncAll && major <= 3 {
            bodyData = removeUnsynchronisation(bodyData)
        }

        var pos = 0
        if (flags & 0x40) != 0 && pos + 4 <= bodyData.count {
            if major == 4 {
                let extSize = Int(readSyncsafe32(bodyData, at: pos))
                pos += max(6, extSize)
            } else {
                let extSize = Int(readUInt32BE(bodyData, at: pos))
                pos += 4 + extSize
            }
        }

        var frames: [RawID3FrameBlock] = []
        var paddingByteCount = 0

        if major == 2 {
            while pos + 6 <= bodyData.count {
                if bodyData[pos] == 0 {
                    paddingByteCount = bodyData.count - pos
                    break
                }
                let id = String(decoding: bodyData[pos..<(pos + 3)], as: UTF8.self)
                let size = (Int(bodyData[pos + 3]) << 16) | (Int(bodyData[pos + 4]) << 8) | Int(bodyData[pos + 5])
                pos += 6
                guard size >= 0, pos + size <= bodyData.count else {
                    unsafeReason = "ID3v2.2 frame sequence is truncated."
                    break
                }
                frames.append(RawID3FrameBlock(id: id, flags: 0, payload: Data(bodyData[pos..<(pos + size)]), majorVersion: major))
                pos += size
            }
        } else {
            while pos + 10 <= bodyData.count {
                if bodyData[pos] == 0 {
                    // Verify remaining tail is pure zero padding (not corrupt trailing frames!)
                    let tail = bodyData[pos..<bodyData.count]
                    if tail.allSatisfy({ $0 == 0 }) {
                        paddingByteCount = tail.count
                    } else if unsafeReason == nil {
                        unsafeReason = "ID3v2 padding region contains non-zero trailing data; raw editing is disabled to prevent data loss."
                    }
                    pos = bodyData.count
                    break
                }
                let idBytes = bodyData[pos..<(pos + 4)]
                guard idBytes.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) }) else {
                    if unsafeReason == nil {
                        unsafeReason = "ID3v2 tag contains non-standard or corrupted frame boundary bytes; raw editing is disabled."
                    }
                    break
                }
                let id = String(decoding: idBytes, as: UTF8.self)
                let frameSize: Int
                if major == 4 {
                    let syncVal = Int(readSyncsafe32(bodyData, at: pos + 4))
                    let rawVal = Int(readUInt32BE(bodyData, at: pos + 4))
                    let hasNonSyncsafeHighBit = (bodyData[pos + 4] | bodyData[pos + 5] | bodyData[pos + 6] | bodyData[pos + 7]) & 0x80 != 0
                    if hasNonSyncsafeHighBit {
                        frameSize = rawVal
                        if unsafeReason == nil {
                            unsafeReason = "ID3v2.4 tag uses non-syncsafe frame sizes; raw editing is disabled for safety."
                        }
                    } else {
                        frameSize = syncVal
                    }
                } else {
                    frameSize = Int(readUInt32BE(bodyData, at: pos + 4))
                }
                let frameFlags = (UInt16(bodyData[pos + 8]) << 8) | UInt16(bodyData[pos + 9])
                // Any low-byte format flag (grouping, compression, encryption, unsync, data-length indicator) -> strictly read-only
                if (frameFlags & 0x00FF) != 0 && unsafeReason == nil {
                    unsafeReason = "ID3v2 frame \(id) uses compressed, encrypted, grouped, or unsynchronised flags; raw editing is disabled."
                }
                pos += 10
                guard frameSize >= 0, pos + frameSize <= bodyData.count else {
                    if unsafeReason == nil {
                        unsafeReason = "ID3v2 frame \(id) is truncated; raw editing is disabled for safety."
                    }
                    break
                }
                var payload = Data(bodyData[pos..<(pos + frameSize)])
                if major == 4 && (frameFlags & 0x0002) != 0 {
                    payload = removeUnsynchronisation(payload)
                }
                frames.append(RawID3FrameBlock(id: id, flags: frameFlags, payload: payload, majorVersion: major))
                pos += frameSize
            }
            if pos < bodyData.count && unsafeReason == nil {
                let tail = bodyData[pos..<bodyData.count]
                if tail.allSatisfy({ $0 == 0 }) {
                    paddingByteCount = tail.count
                } else {
                    unsafeReason = "ID3v2 tag contains unparsed trailing bytes; raw editing is disabled for safety."
                }
            }
        }

        return ParsedID3v2Tag(
            majorVersion: major,
            revision: rev,
            headerFlags: flags,
            tagRange: 0..<tagEnd,
            paddingByteCount: paddingByteCount,
            frames: frames,
            unsafeWriteReason: unsafeReason
        )
    }

    private static func inspectMP3(data: Data) -> ParsedContainerInspection {
        if let parsed = parseID3v2RawTag(data: data) {
            let kind: RawTagContainerKind
            switch parsed.majorVersion {
            case 4: kind = .id3v24
            case 3: kind = .id3v23
            case 2: kind = .id3v22
            default: kind = .unsupported
            }
            let versionStr = "ID3v2.\(parsed.majorVersion).\(parsed.revision)"
            let rawFrames = buildRawTagFrames(
                from: parsed.frames,
                container: kind,
                versionLabel: versionStr,
                allowEditing: parsed.unsafeWriteReason == nil
            )
            return ParsedContainerInspection(
                kind: kind,
                summary: versionStr,
                frames: rawFrames,
                unsupportedWriteReason: parsed.unsafeWriteReason
            )
        }

        if let apeRange = APEv2Codec.findTagRange(in: data),
           let ape = try? APEv2Codec.readTagBytes(in: data, range: apeRange) {
            return buildAPEv2Report(items: ape.items)
        }
        if data.count >= 128 {
            let tail = data.count - 128
            if data[tail] == 0x54 && data[tail + 1] == 0x41 && data[tail + 2] == 0x47 {
                return inspectID3v1(Data(data[tail..<data.count]))
            }
        }
        return ParsedContainerInspection(
            kind: .id3v24,
            summary: "ID3v2.4 (No Existing Tag Header)",
            frames: [],
            unsupportedWriteReason: nil
        )
    }

    private static func buildRawTagFrames(
        from blocks: [RawID3FrameBlock],
        container: RawTagContainerKind,
        versionLabel: String,
        allowEditing: Bool = true
    ) -> [RawTagInspectorFrame] {
        let totals = Dictionary(grouping: blocks, by: { $0.id }).mapValues(\.count)
        var seen: [String: Int] = [:]
        var result: [RawTagInspectorFrame] = []
        result.reserveCapacity(blocks.count)

        for block in blocks {
            let occ = (seen[block.id] ?? 0) + 1
            seen[block.id] = occ
            let decoded = decodeID3FramePayload(id: block.id, payload: block.payload)
            let isEditableFrame = allowEditing && (container == .id3v23 || container == .id3v24) && decoded.isEditableTextFrame
            let opaqueSHA: String? = decoded.isEditableTextFrame
                ? nil
                : SHA256.hash(data: block.payload).map { String(format: "%02x", $0) }.joined()
            result.append(
                RawTagInspectorFrame(
                    container: container,
                    containerVersionLabel: versionLabel,
                    frameIdentifier: block.id,
                    meaning: id3Meaning(for: block.id),
                    occurrenceIndex: occ,
                    duplicateCount: totals[block.id] ?? 1,
                    rawValue: decoded.displayValue,
                    descriptionKey: decoded.descriptionKey,
                    languageCode: decoded.languageCode,
                    encodingLabel: decoded.encodingLabel,
                    binaryPayloadByteCount: block.payload.count,
                    binarySHA256: opaqueSHA,
                    isBinaryOpaque: !decoded.isEditableTextFrame,
                    isEditable: isEditableFrame,
                    editRestrictionReason: isEditableFrame ? nil : "Binary or structured ID3 frame preserved verbatim on write."
                )
            )
        }
        return result
    }

    private struct DecodedID3Payload {
        var displayValue: String
        var descriptionKey: String?
        var languageCode: String?
        var encodingLabel: String
        var isEditableTextFrame: Bool
    }

    private static func decodeID3FramePayload(id: String, payload: Data) -> DecodedID3Payload {
        guard !payload.isEmpty else {
            return DecodedID3Payload(displayValue: "", descriptionKey: nil, languageCode: nil, encodingLabel: "Empty", isEditableTextFrame: id.hasPrefix("T"))
        }

        if id == "TXXX" {
            let enc = payload[0]
            let body = Data(payload.dropFirst(1))
            let (desc, rest) = splitNullTerminatedID3String(body, encodingByte: enc)
            let val = decodeID3String(rest, encodingByte: enc)
            return DecodedID3Payload(
                displayValue: val,
                descriptionKey: desc,
                languageCode: nil,
                encodingLabel: id3EncodingLabel(enc),
                isEditableTextFrame: true
            )
        }

        if id == "COMM" || id == "USLT" {
            guard payload.count >= 4 else {
                return DecodedID3Payload(displayValue: "<malformed \(id)>", descriptionKey: nil, languageCode: nil, encodingLabel: "Binary", isEditableTextFrame: false)
            }
            let enc = payload[0]
            let lang = String(decoding: payload[1..<4], as: UTF8.self)
            let body = Data(payload.dropFirst(4))
            let (desc, rest) = splitNullTerminatedID3String(body, encodingByte: enc)
            let val = decodeID3String(rest, encodingByte: enc)
            return DecodedID3Payload(
                displayValue: val,
                descriptionKey: desc.isEmpty ? nil : desc,
                languageCode: lang,
                encodingLabel: id3EncodingLabel(enc),
                isEditableTextFrame: true
            )
        }

        if id.hasPrefix("T") && id.count == 4 {
            let enc = payload[0]
            let text = decodeID3String(Data(payload.dropFirst(1)), encodingByte: enc)
            return DecodedID3Payload(
                displayValue: text,
                descriptionKey: nil,
                languageCode: nil,
                encodingLabel: id3EncodingLabel(enc),
                isEditableTextFrame: true
            )
        }

        if id.hasPrefix("W") && id != "WXXX" && id.count == 4 {
            let urlStr = String(bytes: payload, encoding: .isoLatin1)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
            return DecodedID3Payload(
                displayValue: urlStr,
                descriptionKey: nil,
                languageCode: nil,
                encodingLabel: "ISO-8859-1",
                isEditableTextFrame: true
            )
        }

        if id == "APIC" {
            return DecodedID3Payload(displayValue: summarizeID3APIC(payload), descriptionKey: nil, languageCode: nil, encodingLabel: "Binary", isEditableTextFrame: false)
        }

        if id == "PRIV" || id == "UFID" {
            if let nul = payload.firstIndex(of: 0x00) {
                let owner = String(bytes: payload[payload.startIndex..<nul], encoding: .isoLatin1) ?? ""
                let binLen = payload.distance(from: payload.index(after: nul), to: payload.endIndex)
                return DecodedID3Payload(
                    displayValue: "\(owner) (\(binLen) B payload)",
                    descriptionKey: owner.isEmpty ? nil : owner,
                    languageCode: nil,
                    encodingLabel: "Binary",
                    isEditableTextFrame: false
                )
            }
        }

        if id == "POPM" {
            if let nul = payload.firstIndex(of: 0x00) {
                let email = String(bytes: payload[payload.startIndex..<nul], encoding: .isoLatin1) ?? ""
                let ratingIdx = payload.index(after: nul)
                let ratingByte = ratingIdx < payload.endIndex ? payload[ratingIdx] : 0
                return DecodedID3Payload(
                    displayValue: "\(email) · rating \(ratingByte)/255",
                    descriptionKey: email.isEmpty ? nil : email,
                    languageCode: nil,
                    encodingLabel: "Binary",
                    isEditableTextFrame: false
                )
            }
        }

        let hexPreview = payload.prefix(12).map { String(format: "%02X", $0) }.joined(separator: " ")
        return DecodedID3Payload(
            displayValue: "Binary (\(payload.count) B) · \(hexPreview)",
            descriptionKey: nil,
            languageCode: nil,
            encodingLabel: "Binary",
            isEditableTextFrame: false
        )
    }

    private static func rewriteMP3ID3v2RawFrames(
        originalData: Data,
        targetMajorVersion: UInt8,
        changes: [RawTagStagedChange]
    ) throws -> Data {
        let existing = parseID3v2RawTag(data: originalData)
        if let unsafe = existing?.unsafeWriteReason {
            throw SonoKeepError.tagWriteFailure(unsafe)
        }
        let audioStart = existing?.tagRange.upperBound ?? 0
        let major: UInt8 = existing?.majorVersion ?? targetMajorVersion
        let revision: UInt8 = existing?.revision ?? 0x00
        let paddingBytes: Int = existing?.paddingByteCount ?? 0
        guard major == 3 || major == 4 else {
            throw SonoKeepError.tagWriteFailure("Only ID3v2.3 and ID3v2.4 raw frame rewrites are supported.")
        }

        struct IndexedID3Frame {
            let origID: String
            let origOccurrence: Int
            var block: RawID3FrameBlock
            var isDeleted: Bool = false
        }
        var indexed: [IndexedID3Frame] = []
        var seen: [String: Int] = [:]
        for frame in (existing?.frames ?? []) {
            let occ = (seen[frame.id] ?? 0) + 1
            seen[frame.id] = occ
            indexed.append(IndexedID3Frame(origID: frame.id, origOccurrence: occ, block: frame))
        }
        var addedFrames: [RawID3FrameBlock] = []

        for change in changes {
            let id = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard id.count == 4, id.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) }) else {
                throw SonoKeepError.tagWriteFailure("ID3v2 frame ID must be 4 uppercase ASCII characters (got '\(change.frameIdentifier)').")
            }

            switch change.kind {
            case .modify:
                guard let idx = indexed.firstIndex(where: { !$0.isDeleted && $0.origID == id && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Could not locate ID3 frame \(id) (#\(change.occurrenceIndex)) to modify.")
                }
                let existingFrame = indexed[idx].block
                let decoded = decodeID3FramePayload(id: existingFrame.id, payload: existingFrame.payload)
                guard decoded.isEditableTextFrame else {
                    throw SonoKeepError.tagWriteFailure("Frame \(id) is binary/opaque and cannot be text-edited.")
                }
                let newPayload = encodeID3TextFramePayload(
                    id: id,
                    value: change.afterValue ?? "",
                    descriptionKey: change.descriptionKey ?? decoded.descriptionKey,
                    languageCode: decoded.languageCode ?? "eng",
                    majorVersion: major
                )
                indexed[idx].block = RawID3FrameBlock(id: id, flags: existingFrame.flags, payload: newPayload, majorVersion: major)

            case .delete:
                guard let idx = indexed.firstIndex(where: { !$0.isDeleted && $0.origID == id && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Could not locate ID3 frame \(id) (#\(change.occurrenceIndex)) to delete.")
                }
                let existingFrame = indexed[idx].block
                let decoded = decodeID3FramePayload(id: existingFrame.id, payload: existingFrame.payload)
                guard decoded.isEditableTextFrame else {
                    throw SonoKeepError.tagWriteFailure("Frame \(id) is binary/opaque and protected from raw deletion.")
                }
                indexed[idx].isDeleted = true

            case .add:
                guard id.hasPrefix("T") || id == "COMM" || id == "USLT" || (id.hasPrefix("W") && id != "WXXX") else {
                    throw SonoKeepError.tagWriteFailure("Adding raw binary frame '\(id)' is not supported; use text frames (T*, TXXX, COMM, USLT, W*).")
                }
                let newPayload = encodeID3TextFramePayload(
                    id: id,
                    value: change.afterValue ?? "",
                    descriptionKey: change.descriptionKey,
                    languageCode: "eng",
                    majorVersion: major
                )
                addedFrames.append(RawID3FrameBlock(id: id, flags: 0, payload: newPayload, majorVersion: major))
            }
        }
        let frames: [RawID3FrameBlock] = indexed.filter { !$0.isDeleted }.map(\.block) + addedFrames

        var body = Data()
        for frame in frames {
            body.append(Data(frame.id.utf8))
            if major == 4 {
                body.append(encodeSyncsafe32(UInt32(frame.payload.count)))
            } else {
                body.append(BinaryEncode.uint32BE(UInt32(frame.payload.count)))
            }
            body.append(UInt8((frame.flags >> 8) & 0xFF))
            body.append(UInt8(frame.flags & 0xFF))
            body.append(frame.payload)
        }
        if paddingBytes > 0 {
            body.append(Data(repeating: 0, count: paddingBytes))
        }

        var out = Data()
        out.append(contentsOf: [0x49, 0x44, 0x33, major, revision, 0x00])
        out.append(encodeSyncsafe32(UInt32(body.count)))
        out.append(body)
        out.append(originalData[audioStart..<originalData.count])
        return out
    }

    private static func encodeID3TextFramePayload(
        id: String,
        value: String,
        descriptionKey: String?,
        languageCode: String,
        majorVersion: UInt8
    ) -> Data {
        if id.hasPrefix("W") && id != "WXXX" {
            return value.data(using: .isoLatin1) ?? Data(value.utf8)
        }
        let useUTF8 = (majorVersion == 4)
        let encByte: UInt8 = useUTF8 ? 0x03 : 0x01

        func encodeText(_ s: String, terminate: Bool) -> Data {
            if useUTF8 {
                var d = Data(s.utf8)
                if terminate { d.append(0x00) }
                return d
            } else {
                var d = Data([0xFF, 0xFE])
                for unit in s.utf16 {
                    d.append(UInt8(unit & 0xFF))
                    d.append(UInt8((unit >> 8) & 0xFF))
                }
                if terminate { d.append(contentsOf: [0x00, 0x00]) }
                return d
            }
        }

        var payload = Data([encByte])
        if id == "TXXX" {
            payload.append(encodeText(descriptionKey ?? "", terminate: true))
            payload.append(encodeText(value, terminate: false))
        } else if id == "COMM" || id == "USLT" {
            let lang = String(languageCode.prefix(3)).padding(toLength: 3, withPad: " ", startingAt: 0)
            payload.append(Data(lang.utf8.prefix(3)))
            payload.append(encodeText(descriptionKey ?? "", terminate: true))
            payload.append(encodeText(value, terminate: false))
        } else {
            payload.append(encodeText(value, terminate: false))
        }
        return payload
    }

    // MARK: - Read-Only Container Inspectors (MP4, Ogg, APEv2, RIFF/DSF, ID3v1)

    private static func inspectMP4(data: Data) -> ParsedContainerInspection {
        let topAtoms = MP4TagCodec.parseChildAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.type == "moov" }) else {
            return ParsedContainerInspection(kind: .mp4, summary: "MP4 / M4A (No moov Atom)", frames: [], unsupportedWriteReason: nil)
        }
        let moovChildren = MP4TagCodec.parseChildAtoms(in: data, range: moov.payloadStart..<moov.end)
        guard let udta = moovChildren.first(where: { $0.type == "udta" }) else {
            return ParsedContainerInspection(kind: .mp4, summary: "MP4 / M4A (No udta/ilst Atoms)", frames: [], unsupportedWriteReason: nil)
        }
        let udtaChildren = MP4TagCodec.parseChildAtoms(in: data, range: udta.payloadStart..<udta.end)
        guard let meta = udtaChildren.first(where: { $0.type == "meta" }), meta.payloadSize >= 4 else {
            return ParsedContainerInspection(kind: .mp4, summary: "MP4 / M4A (No meta Atom)", frames: [], unsupportedWriteReason: nil)
        }
        let metaChildren = MP4TagCodec.parseChildAtoms(in: data, range: (meta.payloadStart + 4)..<meta.end)
        guard let ilst = metaChildren.first(where: { $0.type == "ilst" }) else {
            return ParsedContainerInspection(kind: .mp4, summary: "MP4 / M4A (No ilst Atom)", frames: [], unsupportedWriteReason: nil)
        }
        let ilstItems = MP4TagCodec.parseChildAtoms(in: data, range: ilst.payloadStart..<ilst.end)
        let totals = Dictionary(grouping: ilstItems, by: { $0.type }).mapValues(\.count)
        var seen: [String: Int] = [:]
        var frames: [RawTagInspectorFrame] = []

        for atom in ilstItems {
            let occ = (seen[atom.type] ?? 0) + 1
            seen[atom.type] = occ
            let subAtoms = MP4TagCodec.parseChildAtoms(in: data, range: atom.payloadStart..<atom.end)
            var descKey: String? = nil
            var valueText = ""
            var encodingLabel = "MP4 Atom"
            var isBinary = false

            if atom.type == "----" {
                let mean = subAtoms.first(where: { $0.type == "mean" }).flatMap { s -> String? in
                    guard s.payloadSize >= 4 else { return nil }
                    return String(decoding: data[(s.payloadStart + 4)..<s.end], as: UTF8.self)
                }
                let name = subAtoms.first(where: { $0.type == "name" }).flatMap { s -> String? in
                    guard s.payloadSize >= 4 else { return nil }
                    return String(decoding: data[(s.payloadStart + 4)..<s.end], as: UTF8.self)
                }
                descKey = [mean, name].compactMap { $0 }.joined(separator: ":")
            }

            if let dataAtom = subAtoms.first(where: { $0.type == "data" }), dataAtom.payloadSize >= 8 {
                let dataType = readUInt32BE(data, at: dataAtom.payloadStart)
                let raw = Data(data[(dataAtom.payloadStart + 8)..<dataAtom.end])
                if dataType == 1 {
                    valueText = String(decoding: raw, as: UTF8.self)
                    encodingLabel = "UTF-8"
                } else if dataType == 13 || dataType == 14 {
                    valueText = dataType == 13 ? "JPEG Artwork (\(raw.count) B)" : "PNG Artwork (\(raw.count) B)"
                    encodingLabel = "Binary"
                    isBinary = true
                } else {
                    valueText = raw.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
                    encodingLabel = "MP4 Type \(dataType)"
                    isBinary = true
                }
            }

            frames.append(
                RawTagInspectorFrame(
                    container: .mp4,
                    containerVersionLabel: "MP4 ilst",
                    frameIdentifier: atom.type,
                    meaning: mp4Meaning(for: atom.type),
                    occurrenceIndex: occ,
                    duplicateCount: totals[atom.type] ?? 1,
                    rawValue: valueText,
                    descriptionKey: descKey,
                    encodingLabel: encodingLabel,
                    binaryPayloadByteCount: atom.payloadSize,
                    isBinaryOpaque: isBinary,
                    isEditable: false,
                    editRestrictionReason: "MP4 atoms are read-only in Raw Tag Inspector."
                )
            )
        }
        return ParsedContainerInspection(kind: .mp4, summary: "MP4 / M4A ilst (\(frames.count) atoms)", frames: frames, unsupportedWriteReason: nil)
    }

    private static func inspectOgg(data: Data) -> ParsedContainerInspection {
        let vorbisMarker = Data([0x03, 0x76, 0x6F, 0x72, 0x62, 0x69, 0x73])
        let opusMarker = Data("OpusTags".utf8)
        let payload: Data?
        let summary: String
        if let range = data.range(of: opusMarker) {
            payload = Data(data[range.upperBound..<min(data.count, range.upperBound + 512_000)])
            summary = "Ogg OpusTags"
        } else if let range = data.range(of: vorbisMarker) {
            payload = Data(data[range.upperBound..<min(data.count, range.upperBound + 512_000)])
            summary = "Ogg Vorbis Comment"
        } else {
            payload = nil
            summary = "Ogg (No Comment Header)"
        }

        guard let payload, let vc = parseVorbisCommentEntries(payload: payload) else {
            return ParsedContainerInspection(kind: .vorbisOgg, summary: summary, frames: [], unsupportedWriteReason: nil)
        }
        let totals = Dictionary(grouping: vc.entries, by: { $0.normalizedKey }).mapValues(\.count)
        var seen: [String: Int] = [:]
        let frames = vc.entries.map { entry -> RawTagInspectorFrame in
            let occ = (seen[entry.normalizedKey] ?? 0) + 1
            seen[entry.normalizedKey] = occ
            return RawTagInspectorFrame(
                container: .vorbisOgg,
                containerVersionLabel: summary,
                frameIdentifier: entry.rawKey,
                meaning: vorbisMeaning(for: entry.normalizedKey),
                occurrenceIndex: occ,
                duplicateCount: totals[entry.normalizedKey] ?? 1,
                rawValue: entry.value,
                encodingLabel: "UTF-8",
                binaryPayloadByteCount: entry.rawByteCount,
                isBinaryOpaque: false,
                isEditable: false,
                editRestrictionReason: "Ogg/Opus containers are read-only in Raw Tag Inspector."
            )
        }
        return ParsedContainerInspection(kind: .vorbisOgg, summary: summary, frames: frames, unsupportedWriteReason: nil)
    }

    private static func inspectAPEv2(data: Data) -> ParsedContainerInspection {
        guard let range = APEv2Codec.findTagRange(in: data),
              let parsed = try? APEv2Codec.readTagBytes(in: data, range: range) else {
            return ParsedContainerInspection(kind: .apev2, summary: "APEv2 (No Tag Found)", frames: [], unsupportedWriteReason: nil)
        }
        return buildAPEv2Report(items: parsed.items)
    }

    private static func buildAPEv2Report(items: [APEv2Codec.APEItem]) -> ParsedContainerInspection {
        let totals = Dictionary(grouping: items, by: { $0.key.uppercased() }).mapValues(\.count)
        var seen: [String: Int] = [:]
        let frames = items.map { item -> RawTagInspectorFrame in
            let key = item.key
            let norm = key.uppercased()
            let occ = (seen[norm] ?? 0) + 1
            seen[norm] = occ
            let val = item.isBinary
                ? "Binary (\(item.rawValue.count) B)"
                : item.textValues.joined(separator: " ; ")
            return RawTagInspectorFrame(
                container: .apev2,
                containerVersionLabel: "APEv2",
                frameIdentifier: key,
                meaning: vorbisMeaning(for: norm),
                occurrenceIndex: occ,
                duplicateCount: totals[norm] ?? 1,
                rawValue: val,
                encodingLabel: item.isBinary ? "Binary" : "UTF-8",
                binaryPayloadByteCount: item.rawValue.count,
                isBinaryOpaque: item.isBinary,
                isEditable: false,
                editRestrictionReason: "APEv2 tags are read-only in Raw Tag Inspector."
            )
        }
        return ParsedContainerInspection(kind: .apev2, summary: "APEv2 (\(frames.count) items)", frames: frames, unsupportedWriteReason: nil)
    }

    private static func inspectRIFFOrDSF(data: Data, format: AudioFormat) -> ParsedContainerInspection {
        if format == .dsf, let id3Data = try? RIFFAndDSDCodec.extractDSFTrailingID3(from: data), !id3Data.isEmpty,
           let parsed = parseID3v2RawTag(data: id3Data) {
            let frames = buildRawTagFrames(from: parsed.frames, container: .unsupported, versionLabel: "DSF ID3v2.\(parsed.majorVersion)", allowEditing: false)
                .map { frame -> RawTagInspectorFrame in
                    var copy = frame
                    copy.isEditable = false
                    copy.editRestrictionReason = "DSF trailing ID3 containers are read-only in Raw Tag Inspector."
                    return copy
                }
            return ParsedContainerInspection(kind: .unsupported, summary: "DSF Trailing ID3v2.\(parsed.majorVersion)", frames: frames, unsupportedWriteReason: nil)
        }
        let id3Magic = Data([0x49, 0x44, 0x33])
        if let range = data.range(of: id3Magic, options: .backwards),
           let parsed = parseID3v2RawTag(data: Data(data[range.lowerBound..<data.count])) {
            let frames = buildRawTagFrames(from: parsed.frames, container: .riffInfo, versionLabel: "\(format.displayName) ID3v2.\(parsed.majorVersion)", allowEditing: false)
                .map { frame -> RawTagInspectorFrame in
                    var copy = frame
                    copy.isEditable = false
                    copy.editRestrictionReason = "\(format.displayName) containers are read-only in Raw Tag Inspector."
                    return copy
                }
            return ParsedContainerInspection(kind: .riffInfo, summary: "\(format.displayName) Embedded ID3v2.\(parsed.majorVersion)", frames: frames, unsupportedWriteReason: nil)
        }
        return ParsedContainerInspection(kind: .riffInfo, summary: "\(format.displayName) RIFF / Chunk Container", frames: [], unsupportedWriteReason: nil)
    }

    private static func inspectID3v1(_ slice: Data) -> ParsedContainerInspection {
        guard slice.count == 128 else {
            return ParsedContainerInspection(kind: .id3v1, summary: "ID3v1", frames: [], unsupportedWriteReason: nil)
        }
        func field(_ start: Int, _ len: Int) -> String {
            String(bytes: slice[start..<(start + len)], encoding: .isoLatin1)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? ""
        }
        let pairs: [(String, String, String)] = [
            ("TITLE", "Track Title", field(3, 30)),
            ("ARTIST", "Artist", field(33, 30)),
            ("ALBUM", "Album", field(63, 30)),
            ("YEAR", "Year", field(93, 4)),
            ("COMMENT", "Comment", field(97, 28))
        ]
        let frames = pairs.filter { !$0.2.isEmpty }.map { key, meaning, val in
            RawTagInspectorFrame(
                container: .id3v1,
                containerVersionLabel: "ID3v1",
                frameIdentifier: key,
                meaning: meaning,
                rawValue: val,
                encodingLabel: "ISO-8859-1",
                binaryPayloadByteCount: val.utf8.count,
                isEditable: false,
                editRestrictionReason: "Legacy ID3v1 tags are read-only in Raw Tag Inspector."
            )
        }
        return ParsedContainerInspection(kind: .id3v1, summary: "ID3v1", frames: frames, unsupportedWriteReason: nil)
    }

    // MARK: - Strict Ordered Post-Write Verification

    private static func verifyAppliedChangesStrictly(
        changes: [RawTagStagedChange],
        before: RawTagInspectionReport,
        after: RawTagInspectionReport
    ) throws {
        struct ExpectedFrame: Equatable {
            let id: String // exact casing for FLAC, uppercase for ID3
            let descriptionKey: String?
            let rawValue: String
            let isBinaryOpaque: Bool
            let binaryBytesIfOpaque: Int?
            let binarySHA256IfOpaque: String?
        }

        // Build exact expected sequence from `before` + `changes` matching rewrite ordering
        struct TrackedFrame {
            let origNormalizedID: String
            let origOccurrence: Int
            var id: String
            var descriptionKey: String?
            var rawValue: String
            let isBinaryOpaque: Bool
            let binaryBytesIfOpaque: Int?
            let binarySHA256IfOpaque: String?
            var isDeleted: Bool = false
        }

        var tracked: [TrackedFrame] = before.frames.map { f in
            TrackedFrame(
                origNormalizedID: f.frameIdentifier.uppercased(),
                origOccurrence: f.occurrenceIndex,
                id: f.frameIdentifier,
                descriptionKey: f.descriptionKey,
                rawValue: f.rawValue,
                isBinaryOpaque: f.isBinaryOpaque,
                binaryBytesIfOpaque: f.isBinaryOpaque ? f.binaryPayloadByteCount : nil,
                binarySHA256IfOpaque: f.isBinaryOpaque ? f.binarySHA256 : nil
            )
        }
        var addedExpected: [ExpectedFrame] = []

        for change in changes {
            let rawID = change.frameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let normID = rawID.uppercased()
            switch change.kind {
            case .modify:
                guard let idx = tracked.firstIndex(where: { !$0.isDeleted && $0.origNormalizedID == normID && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Verification baseline missing \(rawID) (#\(change.occurrenceIndex)).")
                }
                tracked[idx].rawValue = change.afterValue ?? ""
                if let desc = change.descriptionKey {
                    tracked[idx].descriptionKey = desc
                }
            case .delete:
                guard let idx = tracked.firstIndex(where: { !$0.isDeleted && $0.origNormalizedID == normID && $0.origOccurrence == change.occurrenceIndex }) else {
                    throw SonoKeepError.tagWriteFailure("Verification baseline missing deleted \(rawID) (#\(change.occurrenceIndex)).")
                }
                tracked[idx].isDeleted = true
            case .add:
                let addedID = (before.containerKind == .vorbisFLAC) ? rawID : normID
                addedExpected.append(
                    ExpectedFrame(
                        id: addedID,
                        descriptionKey: change.descriptionKey,
                        rawValue: change.afterValue ?? "",
                        isBinaryOpaque: false,
                        binaryBytesIfOpaque: nil,
                        binarySHA256IfOpaque: nil
                    )
                )
            }
        }

        // M5: Use exact parsed FLAC VORBIS_COMMENT block insertion position so even an empty VORBIS_COMMENT
        // block occurring AFTER a PICTURE block verifies cleanly!
        let expected: [ExpectedFrame]
        if before.containerKind == .vorbisFLAC {
            let vcInsertionAnchor = before.flacVorbisCommentInsertionFrameIndex
                ?? ((tracked.lastIndex(where: { !$0.isBinaryOpaque }) ?? -1) + 1)
            var built: [ExpectedFrame] = []
            built.reserveCapacity(tracked.count + addedExpected.count)
            for (idx, item) in tracked.enumerated() {
                if idx == vcInsertionAnchor {
                    built.append(contentsOf: addedExpected)
                }
                if !item.isDeleted {
                    built.append(
                        ExpectedFrame(
                            id: item.id,
                            descriptionKey: item.descriptionKey,
                            rawValue: item.rawValue,
                            isBinaryOpaque: item.isBinaryOpaque,
                            binaryBytesIfOpaque: item.binaryBytesIfOpaque,
                            binarySHA256IfOpaque: item.binarySHA256IfOpaque
                        )
                    )
                }
            }
            if vcInsertionAnchor >= tracked.count {
                built.append(contentsOf: addedExpected)
            }
            expected = built
        } else {
            let surviving = tracked.filter { !$0.isDeleted }.map {
                ExpectedFrame(
                    id: $0.id,
                    descriptionKey: $0.descriptionKey,
                    rawValue: $0.rawValue,
                    isBinaryOpaque: $0.isBinaryOpaque,
                    binaryBytesIfOpaque: $0.binaryBytesIfOpaque,
                    binarySHA256IfOpaque: $0.binarySHA256IfOpaque
                )
            }
            expected = surviving + addedExpected
        }

        let actual: [ExpectedFrame] = after.frames.map { f in
            ExpectedFrame(
                id: f.frameIdentifier,
                descriptionKey: f.descriptionKey,
                rawValue: f.rawValue,
                isBinaryOpaque: f.isBinaryOpaque,
                binaryBytesIfOpaque: f.isBinaryOpaque ? f.binaryPayloadByteCount : nil,
                binarySHA256IfOpaque: f.isBinaryOpaque ? f.binarySHA256 : nil
            )
        }

        guard actual == expected else {
            throw SonoKeepError.tagWriteFailure("Post-write frame sequence (\(actual.count) frames) did not match expected sequence (\(expected.count) frames).")
        }
    }

    // MARK: - Binary & Meaning Helpers

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readSyncsafe32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return ((UInt32(data[i]) & 0x7F) << 21)
            | ((UInt32(data[i + 1]) & 0x7F) << 14)
            | ((UInt32(data[i + 2]) & 0x7F) << 7)
            | (UInt32(data[i + 3]) & 0x7F)
    }

    private static func encodeSyncsafe32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ])
    }

    private static func removeUnsynchronisation(_ data: Data) -> Data {
        var out = Data(capacity: data.count)
        var i = data.startIndex
        while i < data.endIndex {
            let b = data[i]
            out.append(b)
            let next = data.index(after: i)
            if b == 0xFF && next < data.endIndex && data[next] == 0x00 {
                i = data.index(after: next)
            } else {
                i = next
            }
        }
        return out
    }

    private static func id3EncodingLabel(_ byte: UInt8) -> String {
        switch byte {
        case 0x00: return "ISO-8859-1"
        case 0x01: return "UTF-16 (BOM)"
        case 0x02: return "UTF-16BE"
        case 0x03: return "UTF-8"
        default: return "Unknown (0x\(String(format: "%02X", byte)))"
        }
    }

    private static func decodeID3String(_ data: Data, encodingByte: UInt8) -> String {
        let trimmed: String
        switch encodingByte {
        case 0x00:
            trimmed = String(bytes: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        case 0x01:
            if data.count >= 2 && data[data.startIndex] == 0xFE && data[data.index(after: data.startIndex)] == 0xFF {
                trimmed = String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) ?? ""
            } else if data.count >= 2 && data[data.startIndex] == 0xFF && data[data.index(after: data.startIndex)] == 0xFE {
                trimmed = String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) ?? ""
            } else {
                trimmed = String(data: data, encoding: .utf16) ?? ""
            }
        case 0x02:
            trimmed = String(data: data, encoding: .utf16BigEndian) ?? ""
        case 0x03:
            trimmed = String(decoding: data, as: UTF8.self)
        default:
            trimmed = String(decoding: data, as: UTF8.self)
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func splitNullTerminatedID3String(_ data: Data, encodingByte: UInt8) -> (String, Data) {
        if encodingByte == 0x01 || encodingByte == 0x02 {
            var idx = data.startIndex
            while data.distance(from: idx, to: data.endIndex) >= 2 {
                let next = data.index(after: idx)
                if data[idx] == 0x00 && data[next] == 0x00 {
                    let prefix = Data(data[data.startIndex..<idx])
                    let restStart = data.index(after: next)
                    return (decodeID3String(prefix, encodingByte: encodingByte), Data(data[restStart..<data.endIndex]))
                }
                idx = data.index(idx, offsetBy: 2)
            }
            return (decodeID3String(data, encodingByte: encodingByte), Data())
        } else {
            if let nul = data.firstIndex(of: 0x00) {
                let prefix = Data(data[data.startIndex..<nul])
                let rest = Data(data[data.index(after: nul)..<data.endIndex])
                return (decodeID3String(prefix, encodingByte: encodingByte), rest)
            }
            return (decodeID3String(data, encodingByte: encodingByte), Data())
        }
    }

    private static func summarizeID3APIC(_ payload: Data) -> String {
        guard payload.count > 2 else { return "Embedded Artwork (\(payload.count) B)" }
        let body = Data(payload.dropFirst(1))
        if let nul = body.firstIndex(of: 0x00) {
            let mime = String(bytes: body[body.startIndex..<nul], encoding: .isoLatin1) ?? "image"
            return "\(mime) (\(payload.count) B)"
        }
        return "Embedded Artwork (\(payload.count) B)"
    }

    private static func summarizeFLACPictureBlock(_ payload: Data) -> String {
        guard payload.count >= 8 else { return "FLAC Picture (\(payload.count) B)" }
        let mimeLen = Int(readUInt32BE(payload, at: 4))
        guard mimeLen >= 0, 8 + mimeLen <= payload.count else {
            return "FLAC Picture (\(payload.count) B)"
        }
        let mime = String(decoding: payload[8..<(8 + mimeLen)], as: UTF8.self)
        return "\(mime.isEmpty ? "image" : mime) (\(payload.count) B)"
    }

    private static func id3Meaning(for id: String) -> String {
        switch id {
        case "TIT2": return "Track Title"
        case "TPE1": return "Lead Artist"
        case "TPE2": return "Album Artist"
        case "TPE3": return "Conductor"
        case "TALB": return "Album"
        case "TCON": return "Genre"
        case "TCOM": return "Composer"
        case "TRCK": return "Track Number"
        case "TPOS": return "Disc Number"
        case "TDRC": return "Recording Date"
        case "TYER": return "Year (ID3v2.3)"
        case "TDOR", "TORY": return "Original Release Year"
        case "TBPM": return "Tempo (BPM)"
        case "TKEY": return "Musical Key"
        case "TIT1": return "Grouping / Work"
        case "MVNM": return "Movement Name"
        case "MVIN": return "Movement Number"
        case "TPUB": return "Record Label / Publisher"
        case "TSRC": return "ISRC"
        case "TCOP": return "Copyright"
        case "TCMP": return "Compilation Flag"
        case "TMOO": return "Mood"
        case "TSOT": return "Sort Title"
        case "TSOP": return "Sort Artist"
        case "TSOA": return "Sort Album"
        case "TSO2": return "Sort Album Artist"
        case "TSOC": return "Sort Composer"
        case "TXXX": return "User-Defined Text"
        case "COMM": return "Comment"
        case "USLT": return "Unsynchronised Lyrics"
        case "SYLT": return "Synchronised Lyrics"
        case "APIC": return "Embedded Picture"
        case "PRIV": return "Private Binary Frame"
        case "GEOB": return "General Encapsulated Object"
        case "UFID": return "Unique File Identifier"
        case "POPM": return "Popularimeter (Rating/Plays)"
        case "TENC": return "Encoded By"
        case "TSSE": return "Encoding Software / Settings"
        default: return "Raw ID3 Frame"
        }
    }

    private static func vorbisMeaning(for key: String) -> String {
        switch key.uppercased() {
        case "TITLE": return "Track Title"
        case "ARTIST": return "Artist"
        case "ALBUM": return "Album"
        case "ALBUMARTIST", "ALBUM ARTIST": return "Album Artist"
        case "GENRE": return "Genre"
        case "DATE": return "Release Date"
        case "YEAR": return "Year"
        case "ORIGINALDATE", "ORIGINALYEAR": return "Original Release Year"
        case "TRACKNUMBER": return "Track Number"
        case "TRACKTOTAL", "TOTALTRACKS": return "Total Tracks"
        case "DISCNUMBER": return "Disc Number"
        case "DISCTOTAL", "TOTALDISCS": return "Total Discs"
        case "COMPOSER": return "Composer"
        case "CONDUCTOR": return "Conductor"
        case "PERFORMER": return "Performer"
        case "WORK": return "Classical Work"
        case "MOVEMENT", "MOVEMENTNAME": return "Movement Name"
        case "COMMENT", "DESCRIPTION": return "Comment"
        case "GROUPING", "CONTENTGROUP": return "Grouping"
        case "LABEL", "ORGANIZATION", "PUBLISHER": return "Record Label"
        case "CATALOGNUMBER": return "Catalog Number"
        case "ISRC": return "ISRC"
        case "BARCODE", "UPC": return "Barcode / UPC"
        case "BPM", "TEMPO": return "Tempo (BPM)"
        case "INITIALKEY", "KEY": return "Musical Key"
        case "MOOD": return "Mood"
        case "STYLE": return "Style"
        case "LYRICS", "UNSYNCEDLYRICS": return "Lyrics"
        case "SYNCEDLYRICS": return "Synced Lyrics (LRC)"
        case "REPLAYGAIN_TRACK_GAIN": return "ReplayGain Track Gain"
        case "REPLAYGAIN_TRACK_PEAK": return "ReplayGain Track Peak"
        case "REPLAYGAIN_ALBUM_GAIN": return "ReplayGain Album Gain"
        case "REPLAYGAIN_ALBUM_PEAK": return "ReplayGain Album Peak"
        case "MUSICBRAINZ_TRACKID", "MUSICBRAINZ_RECORDINGID": return "MusicBrainz Recording ID"
        case "MUSICBRAINZ_ALBUMID": return "MusicBrainz Release ID"
        case "MUSICBRAINZ_ARTISTID": return "MusicBrainz Artist ID"
        case "DISCOGS_RELEASE_ID": return "Discogs Release ID"
        case "PICTURE": return "Embedded Cover Artwork"
        default: return "Custom Vorbis Comment"
        }
    }

    private static func mp4Meaning(for atom: String) -> String {
        switch atom {
        case "©nam": return "Track Title"
        case "©ART": return "Artist"
        case "aART": return "Album Artist"
        case "©alb": return "Album"
        case "©gen", "gnre": return "Genre"
        case "©day": return "Release Date"
        case "trkn": return "Track Number"
        case "disk": return "Disc Number"
        case "©wrt": return "Composer"
        case "©cmt": return "Comment"
        case "©grp": return "Grouping"
        case "©lyr": return "Lyrics"
        case "tmpo": return "Tempo (BPM)"
        case "covr": return "Embedded Cover Artwork"
        case "cpil": return "Compilation Flag"
        case "pgap": return "Gapless Playback Flag"
        case "----": return "Freeform Custom Atom"
        default: return "MP4 Metadata Atom"
        }
    }
}
