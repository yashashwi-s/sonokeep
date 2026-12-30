import Foundation

/// Deterministic SplitMix64 generator used for reproducible random sorting and Auto-DJ mixes.
public struct SeededRandomGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        self.state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension SmartPlaylist {
    /// Mac and phone draw the same songs from a playlist in random order when they decide what belongs on the phone.
    public var syncRandomSeed: UInt64 {
        withUnsafeBytes(of: id.uuid) { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
    }
}

/// Evaluates `SmartPlaylist` rule trees, sorting, whole-albums mode, and limits over a track collection.
public struct SmartPlaylistEvaluator: Sendable {
    private let virtualTagEngine: VirtualTagEngine

    public init(virtualTagEngine: VirtualTagEngine = .shared) {
        self.virtualTagEngine = virtualTagEngine
    }

    // MARK: - Public Evaluation API

    public func evaluate(
        _ playlist: SmartPlaylist,
        tracks: [Track],
        virtualTagDefinitions: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        precomputedVirtualTags: [UUID: [String: String]]? = nil,
        sourceNames: [UUID: String] = [:],
        referenceDate: Date = Date(),
        randomSeed: UInt64? = nil,
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        visitedPlaylistIDs: Set<UUID> = []
    ) -> [Track] {
        // Strict cycle guard for self-referencing or mutually recursive smart playlists.
        guard !visitedPlaylistIDs.contains(playlist.id) else {
            return []
        }

        var nextVisited = visitedPlaylistIDs
        nextVisited.insert(playlist.id)

        let candidatePool = playlist.excludeOffline ? tracks.filter { !$0.isOffline } : tracks
        let definitionsByKey = buildDefinitionMap(virtualTagDefinitions)

        let matchedTracks: [Track]
        if playlist.rootGroup.children.isEmpty {
            matchedTracks = candidatePool
        } else {
            var playlistContext = PlaylistEvaluationContext(
                allTracks: tracks,
                virtualTagDefinitions: virtualTagDefinitions,
                precomputedVirtualTags: precomputedVirtualTags,
                sourceNames: sourceNames,
                referenceDate: referenceDate,
                randomSeed: randomSeed,
                manualPlaylists: manualPlaylists,
                smartPlaylists: smartPlaylists,
                visitedPlaylistIDs: nextVisited
            )
            let compiledRoot = compileGroup(
                playlist.rootGroup,
                definitionsByKey: definitionsByKey,
                referenceDate: referenceDate,
                playlistContext: &playlistContext
            )
            matchedTracks = candidatePool.filter { track in
                let vtags = precomputedVirtualTags?[track.id] ?? [:]
                return evaluateCompiledGroup(
                    compiledRoot,
                    track: track,
                    virtualTags: vtags,
                    sourceNames: sourceNames
                )
            }
        }

        // Every playlist draws for itself. With one seed for all, two of "25 random songs" would hold the same 25.
        let ownSeed = randomSeed.map { $0 &+ playlist.syncRandomSeed }

        if playlist.wholeAlbumsMode {
            return evaluateWholeAlbums(
                matchedTracks: matchedTracks,
                allEligibleTracks: candidatePool,
                playlist: playlist,
                randomSeed: ownSeed
            )
        }

        let sorted = sortTracks(
            matchedTracks,
            by: playlist.sortBy,
            ascending: playlist.sortAscending,
            randomSeed: ownSeed
        )

        guard let limit = playlist.limit, limit.amount >= 0 else {
            return sorted
        }
        return applyTrackLimit(sorted, limit: limit)
    }

    public func matches(
        group: SmartRuleGroup,
        track: Track,
        virtualTags: [String: String] = [:],
        virtualTagDefinitions: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        sourceNames: [UUID: String] = [:],
        referenceDate: Date = Date(),
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        visitedPlaylistIDs: Set<UUID> = []
    ) -> Bool {
        let definitionsByKey = buildDefinitionMap(virtualTagDefinitions)
        var playlistContext = PlaylistEvaluationContext(
            allTracks: [track],
            virtualTagDefinitions: virtualTagDefinitions,
            precomputedVirtualTags: virtualTags.isEmpty ? nil : [track.id: virtualTags],
            sourceNames: sourceNames,
            referenceDate: referenceDate,
            randomSeed: nil,
            manualPlaylists: manualPlaylists,
            smartPlaylists: smartPlaylists,
            visitedPlaylistIDs: visitedPlaylistIDs
        )
        let compiled = compileGroup(
            group,
            definitionsByKey: definitionsByKey,
            referenceDate: referenceDate,
            playlistContext: &playlistContext
        )
        return evaluateCompiledGroup(
            compiled,
            track: track,
            virtualTags: virtualTags,
            sourceNames: sourceNames
        )
    }

    public func matches(
        predicate: SmartRulePredicate,
        track: Track,
        virtualTags: [String: String] = [:],
        virtualTagDefinitions: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        sourceNames: [UUID: String] = [:],
        referenceDate: Date = Date(),
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        visitedPlaylistIDs: Set<UUID> = []
    ) -> Bool {
        let definitionsByKey = buildDefinitionMap(virtualTagDefinitions)
        var playlistContext = PlaylistEvaluationContext(
            allTracks: [track],
            virtualTagDefinitions: virtualTagDefinitions,
            precomputedVirtualTags: virtualTags.isEmpty ? nil : [track.id: virtualTags],
            sourceNames: sourceNames,
            referenceDate: referenceDate,
            randomSeed: nil,
            manualPlaylists: manualPlaylists,
            smartPlaylists: smartPlaylists,
            visitedPlaylistIDs: visitedPlaylistIDs
        )
        let compiled = compilePredicate(
            predicate,
            definitionsByKey: definitionsByKey,
            referenceDate: referenceDate,
            calendar: Calendar.current,
            playlistContext: &playlistContext
        )
        return evaluateCompiledPredicate(
            compiled,
            track: track,
            virtualTags: virtualTags,
            sourceNames: sourceNames
        )
    }

    // MARK: - Compiled Rule Representation (Pre-parsed once outside track loops)

    private struct PlaylistEvaluationContext {
        let allTracks: [Track]
        let virtualTagDefinitions: [VirtualTagDefinition]
        let precomputedVirtualTags: [UUID: [String: String]]?
        let sourceNames: [UUID: String]
        let referenceDate: Date
        let randomSeed: UInt64?
        let manualPlaylists: [ManualPlaylist]
        let smartPlaylists: [SmartPlaylist]
        let visitedPlaylistIDs: Set<UUID>
        var manualTrackIDSets: [UUID: Set<UUID>] = [:]
        var smartTrackIDSets: [UUID: Set<UUID>] = [:]
    }

    private struct CompiledRuleGroup {
        let matchMode: RuleMatchMode
        let children: [CompiledRuleNode]
    }

    private enum CompiledRuleNode {
        case predicate(CompiledPredicate)
        case group(CompiledRuleGroup)
    }

    private struct CompiledPredicate {
        let field: SmartRuleField
        let fieldKey: String
        let op: SmartRuleOperator
        let rawValue: String
        let trimmedValue: String
        let rawSecondary: String?
        let boolTarget: Bool
        let numberTarget: Double?
        let numberMin: Double?
        let numberMax: Double?
        let dateTarget: Date?
        let dateMin: Date?
        let dateMax: Date?
        /// Where a typed year or day ends. Nil for an exact time.
        let dateTargetEnd: Date?
        let dateMaxEnd: Date?
        let inLastDaysCutoff: Date?
        let inLastDaysUpper: Date?
        let calendar: Calendar
        let compiledRegex: NSRegularExpression?
        let compiledVirtualTag: CompiledVirtualTag?
        let playlistMemberTrackIDs: Set<UUID>?
        let playlistMatchNegated: Bool
        let playlistConstantResult: Bool?
    }

    private func compileGroup(
        _ group: SmartRuleGroup,
        definitionsByKey: [String: VirtualTagDefinition],
        referenceDate: Date,
        playlistContext: inout PlaylistEvaluationContext
    ) -> CompiledRuleGroup {
        let calendar = Calendar.current
        return compileGroupImpl(
            group,
            definitionsByKey: definitionsByKey,
            referenceDate: referenceDate,
            calendar: calendar,
            playlistContext: &playlistContext
        )
    }

    private func compileGroupImpl(
        _ group: SmartRuleGroup,
        definitionsByKey: [String: VirtualTagDefinition],
        referenceDate: Date,
        calendar: Calendar,
        playlistContext: inout PlaylistEvaluationContext
    ) -> CompiledRuleGroup {
        let children: [CompiledRuleNode] = group.children.map { child in
            switch child {
            case .predicate(let p):
                return .predicate(compilePredicate(
                    p,
                    definitionsByKey: definitionsByKey,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    playlistContext: &playlistContext
                ))
            case .group(let g):
                return .group(compileGroupImpl(
                    g,
                    definitionsByKey: definitionsByKey,
                    referenceDate: referenceDate,
                    calendar: calendar,
                    playlistContext: &playlistContext
                ))
            }
        }
        return CompiledRuleGroup(matchMode: group.matchMode, children: children)
    }

    private func compilePredicate(
        _ predicate: SmartRulePredicate,
        definitionsByKey: [String: VirtualTagDefinition],
        referenceDate: Date,
        calendar: Calendar,
        playlistContext: inout PlaylistEvaluationContext
    ) -> CompiledPredicate {
        let trimmedValue = predicate.value.trimmingCharacters(in: .whitespaces)
        let trimmedSecondary = predicate.secondaryValue?.trimmingCharacters(in: .whitespaces)
        let fieldKey = (predicate.fieldKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let numberTarget = Double(trimmedValue)
        let numberSecondary = trimmedSecondary.flatMap(Double.init)
        let numberMin: Double?
        let numberMax: Double?
        if let low = numberTarget, let high = numberSecondary {
            numberMin = min(low, high)
            numberMax = max(low, high)
        } else {
            numberMin = nil
            numberMax = nil
        }

        let isDateField = (predicate.field == .lastPlayed || predicate.field == .dateAdded || predicate.field == .dateModified)
        var dateTarget: Date? = nil
        var dateMin: Date? = nil
        var dateMax: Date? = nil
        var dateTargetEnd: Date? = nil
        var dateMaxEnd: Date? = nil
        var inLastDaysCutoff: Date? = nil
        var inLastDaysUpper: Date? = nil

        if isDateField {
            switch predicate.op {
            case .inLastDays, .notInLastDays:
                if let days = numberTarget {
                    // Whole days follow the calendar, so a clock change does not shift the cutoff by an hour.
                    let wholeDays = days == days.rounded() && abs(days) < 1_000_000
                    inLastDaysCutoff = (wholeDays ? calendar.date(byAdding: .day, value: -Int(days), to: referenceDate) : nil)
                        ?? referenceDate.addingTimeInterval(-days * 86400.0)
                    inLastDaysUpper = referenceDate.addingTimeInterval(60.0)
                }
            case .equals, .notEquals, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
                dateTarget = parseDate(predicate.value, timeZone: calendar.timeZone)
                dateTargetEnd = dateTarget.flatMap { endOfTypedDate(predicate.value, startingAt: $0, timeZone: calendar.timeZone) }
            case .between:
                let parsedTarget = parseDate(predicate.value, timeZone: calendar.timeZone)
                dateTarget = parsedTarget
                if let target = parsedTarget, let sec = predicate.secondaryValue, let upper = parseDate(sec, timeZone: calendar.timeZone) {
                    dateMin = min(target, upper)
                    dateMax = max(target, upper)
                    dateMaxEnd = endOfTypedDate(target > upper ? predicate.value : sec, startingAt: max(target, upper), timeZone: calendar.timeZone)
                }
            default:
                break
            }
        }

        let compiledRegex: NSRegularExpression?
        if predicate.op == .regexMatches || predicate.op == .regexNotMatches {
            compiledRegex = compileRegex(predicate.value)
        } else {
            compiledRegex = nil
        }

        let compiledVirtualTag: CompiledVirtualTag?
        if predicate.field == .virtualTag, let def = definitionsByKey[fieldKey.lowercased()] {
            compiledVirtualTag = try? virtualTagEngine.compile(def)
        } else {
            compiledVirtualTag = nil
        }

        var playlistMemberTrackIDs: Set<UUID>? = nil
        var playlistMatchNegated = false
        var playlistConstantResult: Bool? = nil
        if predicate.field == .playlist {
            let resolved = resolvePlaylistMembership(
                op: predicate.op,
                rawValue: predicate.value,
                trimmedValue: trimmedValue,
                compiledRegex: compiledRegex,
                context: &playlistContext
            )
            playlistMemberTrackIDs = resolved.memberTrackIDs
            playlistMatchNegated = resolved.negated
            playlistConstantResult = resolved.constantResult
        }

        return CompiledPredicate(
            field: predicate.field,
            fieldKey: fieldKey,
            op: predicate.op,
            rawValue: predicate.value,
            trimmedValue: trimmedValue,
            rawSecondary: predicate.secondaryValue,
            boolTarget: isTruthyString(predicate.value),
            numberTarget: numberTarget,
            numberMin: numberMin,
            numberMax: numberMax,
            dateTarget: dateTarget,
            dateMin: dateMin,
            dateMax: dateMax,
            dateTargetEnd: dateTargetEnd,
            dateMaxEnd: dateMaxEnd,
            inLastDaysCutoff: inLastDaysCutoff,
            inLastDaysUpper: inLastDaysUpper,
            calendar: calendar,
            compiledRegex: compiledRegex,
            compiledVirtualTag: compiledVirtualTag,
            playlistMemberTrackIDs: playlistMemberTrackIDs,
            playlistMatchNegated: playlistMatchNegated,
            playlistConstantResult: playlistConstantResult
        )
    }

    private func resolvePlaylistMembership(
        op: SmartRuleOperator,
        rawValue: String,
        trimmedValue: String,
        compiledRegex: NSRegularExpression?,
        context: inout PlaylistEvaluationContext
    ) -> (memberTrackIDs: Set<UUID>, negated: Bool, constantResult: Bool?) {
        func manualMembers(_ playlist: ManualPlaylist) -> Set<UUID> {
            if let cached = context.manualTrackIDSets[playlist.id] {
                return cached
            }
            let set = Set(playlist.trackIDs)
            context.manualTrackIDSets[playlist.id] = set
            return set
        }

        func smartMembers(_ playlist: SmartPlaylist) -> Set<UUID> {
            if context.visitedPlaylistIDs.contains(playlist.id) {
                return []
            }
            if let cached = context.smartTrackIDSets[playlist.id] {
                return cached
            }
            let evaluated = evaluate(
                playlist,
                tracks: context.allTracks,
                virtualTagDefinitions: context.virtualTagDefinitions,
                precomputedVirtualTags: context.precomputedVirtualTags,
                sourceNames: context.sourceNames,
                referenceDate: context.referenceDate,
                randomSeed: context.randomSeed,
                manualPlaylists: context.manualPlaylists,
                smartPlaylists: context.smartPlaylists,
                visitedPlaylistIDs: context.visitedPlaylistIDs
            )
            let set = Set(evaluated.map(\.id))
            context.smartTrackIDSets[playlist.id] = set
            return set
        }

        let targetUUID = UUID(uuidString: trimmedValue)

        func playlistMatchesTarget(id: UUID, name: String) -> Bool {
            if let targetUUID, id == targetUUID {
                return true
            }
            switch op {
            case .equals, .notEquals:
                guard !trimmedValue.isEmpty else { return false }
                return stringsEqualCI(id.uuidString, trimmedValue) || stringsEqualCI(name, rawValue)
            case .contains, .notContains:
                guard !rawValue.isEmpty else { return true }
                return stringsEqualCI(id.uuidString, trimmedValue)
                    || name.range(of: rawValue, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            case .startsWith:
                return rawValue.isEmpty || hasPrefixCIDiacritic(name, prefix: rawValue)
            case .endsWith:
                return rawValue.isEmpty || hasSuffixCIDiacritic(name, suffix: rawValue)
            case .regexMatches, .regexNotMatches:
                guard let compiledRegex else { return false }
                return matchesRegex(compiledRegex, text: name) || matchesRegex(compiledRegex, text: id.uuidString)
            case .isEmpty, .isNotEmpty, .isTrue, .isFalse:
                return true
            default:
                return false
            }
        }

        switch op {
        case .contains where rawValue.isEmpty:
            return ([], false, true)
        case .notContains where rawValue.isEmpty:
            return ([], false, false)
        case .regexMatches where compiledRegex == nil,
             .regexNotMatches where compiledRegex == nil:
            return ([], false, false)
        default:
            break
        }

        var members = Set<UUID>()
        for mp in context.manualPlaylists where playlistMatchesTarget(id: mp.id, name: mp.name) {
            members.formUnion(manualMembers(mp))
        }
        for sp in context.smartPlaylists where playlistMatchesTarget(id: sp.id, name: sp.name) {
            members.formUnion(smartMembers(sp))
        }

        switch op {
        case .equals, .contains, .startsWith, .endsWith, .regexMatches, .isNotEmpty, .isTrue:
            return (members, false, nil)
        case .notEquals, .notContains, .regexNotMatches, .isEmpty, .isFalse:
            return (members, true, nil)
        default:
            return ([], false, false)
        }
    }

    // MARK: - Rule Evaluation

    private func buildDefinitionMap(_ definitions: [VirtualTagDefinition]) -> [String: VirtualTagDefinition] {
        var map: [String: VirtualTagDefinition] = [:]
        for def in VirtualTagDefinition.builtIns {
            map[def.key.lowercased()] = def
        }
        for def in definitions {
            map[def.key.lowercased()] = def
        }
        return map
    }

    private func evaluateCompiledGroup(
        _ group: CompiledRuleGroup,
        track: Track,
        virtualTags: [String: String],
        sourceNames: [UUID: String]
    ) -> Bool {
        guard !group.children.isEmpty else { return true }
        switch group.matchMode {
        case .all:
            for child in group.children {
                if !evaluateCompiledNode(child, track: track, virtualTags: virtualTags, sourceNames: sourceNames) {
                    return false
                }
            }
            return true
        case .any:
            for child in group.children {
                if evaluateCompiledNode(child, track: track, virtualTags: virtualTags, sourceNames: sourceNames) {
                    return true
                }
            }
            return false
        case .none:
            for child in group.children {
                if evaluateCompiledNode(child, track: track, virtualTags: virtualTags, sourceNames: sourceNames) {
                    return false
                }
            }
            return true
        }
    }

    private func evaluateCompiledNode(
        _ node: CompiledRuleNode,
        track: Track,
        virtualTags: [String: String],
        sourceNames: [UUID: String]
    ) -> Bool {
        switch node {
        case .predicate(let p):
            return evaluateCompiledPredicate(p, track: track, virtualTags: virtualTags, sourceNames: sourceNames)
        case .group(let g):
            return evaluateCompiledGroup(g, track: track, virtualTags: virtualTags, sourceNames: sourceNames)
        }
    }

    private func evaluateCompiledPredicate(
        _ predicate: CompiledPredicate,
        track: Track,
        virtualTags: [String: String],
        sourceNames: [UUID: String]
    ) -> Bool {
        let effectiveLossless = track.isLossless || track.format.isLossless
        let effectiveHiRes = track.computedIsHiRes || (effectiveLossless && (track.sampleRate > 48000 || track.bitDepth > 16))

        switch predicate.field {
        // Single-value string fields
        case .title:
            // A song without a title is listed by its file name, so rules about the words look there too.
            let asksForNoTitle = predicate.op == .isEmpty || predicate.op == .isNotEmpty || predicate.rawValue.isEmpty
            return evalStrings([asksForNoTitle ? track.title : track.displayTitle], predicate: predicate)
        case .album:
            return evalStrings([track.album], predicate: predicate)
        case .work:
            return evalStrings(track.work.map { [$0] } ?? [], predicate: predicate)
        case .movement:
            return evalStrings(track.movement.map { [$0] } ?? [], predicate: predicate)
        case .comment:
            return evalStrings(track.comment.map { [$0] } ?? [], predicate: predicate)
        case .grouping:
            return evalStrings(track.grouping.map { [$0] } ?? [], predicate: predicate)
        case .recordLabel:
            return evalStrings(track.recordLabel.map { [$0] } ?? [], predicate: predicate)
        case .filePath:
            return evalStrings([track.filePath], predicate: predicate)
        case .sourceID:
            return evalStrings(track.sourceID.map { [$0.uuidString] } ?? [], predicate: predicate)
        case .sourceName:
            let name = track.sourceID.flatMap { sourceNames[$0] } ?? ""
            return evalStrings(name.isEmpty ? [] : [name], predicate: predicate)
        case .format:
            var values = [track.format.rawValue, track.format.displayName]
            if !track.codecName.isEmpty { values.append(track.codecName) }
            if track.format.isDSD { values.append("dsd") }
            return evalStrings(values, predicate: predicate)

        // Multi-value string fields
        case .artist:
            return evalStrings(track.artists, predicate: predicate)
        case .albumArtist:
            return evalStrings(track.albumArtists, predicate: predicate)
        case .genre:
            return evalStrings(track.genres, predicate: predicate)
        case .composer:
            return evalStrings(track.composers, predicate: predicate)
        case .conductor:
            return evalStrings(track.conductors, predicate: predicate)
        case .performer:
            return evalStrings(track.performers, predicate: predicate)
        case .mood:
            return evalStrings(track.moods, predicate: predicate)
        case .style:
            return evalStrings(track.styles, predicate: predicate)

        // Any text across all textual fields
        case .anyText:
            var fields: [[String]] = [
                [track.title], [track.displayTitle], [track.album], [track.filePath], track.artists, track.albumArtists, track.genres,
                track.composers, track.conductors, track.performers, track.moods, track.styles
            ]
            for text in [track.work, track.movement, track.orchestra, track.comment, track.grouping, track.recordLabel] {
                if let text { fields.append([text]) }
            }
            if let sid = track.sourceID, let sName = sourceNames[sid] { fields.append([sName]) }
            fields.append(contentsOf: track.customFields.values)
            switch predicate.op {
            // Each field on its own, as in the search. A pattern must not begin in the title and end in the album.
            case .contains, .regexMatches: return fields.contains { evalStrings($0, predicate: predicate) }
            case .notContains, .regexNotMatches: return fields.allSatisfy { evalStrings($0, predicate: predicate) }
            default: return evalStrings(fields.flatMap { $0 }, predicate: predicate)
            }

        // Virtual tag
        case .virtualTag:
            let key = predicate.fieldKey
            let resolved: String
            if let pre = virtualTags[key] {
                resolved = pre
            } else if let ci = virtualTags.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value {
                resolved = ci
            } else if let compiled = predicate.compiledVirtualTag {
                resolved = compiled.evaluate(for: track)
            } else {
                resolved = ""
            }
            return evalDynamicStrings(resolved.isEmpty ? [] : [resolved], predicate: predicate)

        // Playlist membership (manual & smart playlists with cycle guard)
        case .playlist:
            if let constant = predicate.playlistConstantResult {
                return constant
            }
            let isMember = predicate.playlistMemberTrackIDs?.contains(track.id) ?? false
            return predicate.playlistMatchNegated ? !isMember : isMember

        // Custom field
        case .customField:
            let key = predicate.fieldKey
            let values: [String]
            if let exact = track.customFields[key] {
                values = exact
            } else if let ci = track.customFields.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value {
                values = ci
            } else {
                values = []
            }
            return evalDynamicStrings(values, predicate: predicate)

        // Numeric fields
        case .year:
            return evalNumber(track.year.map(Double.init), predicate: predicate)
        case .originalYear:
            return evalNumber(track.originalYear.map(Double.init), predicate: predicate)
        case .trackNumber:
            return evalNumber(track.trackNumber.map(Double.init), predicate: predicate)
        case .discNumber:
            return evalNumber(track.discNumber.map(Double.init), predicate: predicate)
        case .bpm:
            return evalNumber(track.bpm.map(Double.init), predicate: predicate)
        case .rating:
            return evalNumber(Double(track.rating), predicate: predicate)
        case .playCount:
            return evalNumber(Double(track.playCount), predicate: predicate)
        case .skipCount:
            return evalNumber(Double(track.skipCount), predicate: predicate)
        case .duration:
            return evalNumber(track.effectiveDurationSeconds, predicate: predicate)
        case .bitrate:
            return evalNumber(Double(track.bitrateKbps), predicate: predicate)
        case .sampleRate:
            return evalNumber(Double(track.sampleRate), predicate: predicate)
        case .bitDepth:
            return evalNumber(Double(track.bitDepth), predicate: predicate)
        case .artworkWidth:
            return evalNumber(Double(track.artworkWidth), predicate: predicate)
        case .dynamicRange:
            return evalNumber(track.dynamicRangeDR.map(Double.init), predicate: predicate)
        case .integrity:
            return evalIntegrity(track, predicate: predicate)

        // Date fields
        case .lastPlayed:
            return evalDate(track.lastPlayed, predicate: predicate)
        case .dateAdded:
            return evalDate(track.dateAdded, predicate: predicate)
        case .dateModified:
            return evalDate(track.dateModified, predicate: predicate)

        // Boolean fields
        case .isLoved:
            return evalBool(track.isLoved, predicate: predicate)
        case .isSkippedInAutomation:
            return evalBool(track.isSkippedInAutomation, predicate: predicate)
        case .isLossless:
            return evalBool(effectiveLossless, predicate: predicate)
        case .isHiRes:
            return evalBool(effectiveHiRes, predicate: predicate)
        case .isOffline:
            return evalBool(track.isOffline, predicate: predicate)
        case .isCorrupt:
            return evalBool(track.isCorrupt, predicate: predicate)
        case .isCompilation:
            return evalBool(track.isCompilation, predicate: predicate)
        case .hasArtwork:
            return evalBool(track.hasFrontCover || track.artworkHash != nil, predicate: predicate)
        case .hasLyrics:
            return evalBool(track.hasLyrics, predicate: predicate)
        case .hasReplayGain:
            return evalBool(track.replayGainTrackDb != nil || track.replayGainAlbumDb != nil, predicate: predicate)
        }
    }

    private func evalIntegrity(
        _ track: Track,
        predicate: CompiledPredicate
    ) -> Bool {
        let verdict = SpectralVerdict.resolved(from: track.spectralVerdict)
        let tokenMatches = verdict.matchesFilterToken(predicate.trimmedValue)
        switch predicate.op {
        case .equals, .contains:
            return tokenMatches
        case .notEquals, .notContains:
            return !tokenMatches
        case .isEmpty:
            return verdict == .unscanned
        case .isNotEmpty:
            return verdict != .unscanned
        case .isTrue:
            return verdict.isSuspect
        case .isFalse:
            return !verdict.isSuspect
        default:
            return evalStrings([verdict.rawValue], predicate: predicate)
        }
    }

    // MARK: - Type-specific Operator Evaluators

    private func evalDynamicStrings(
        _ values: [String],
        predicate: CompiledPredicate
    ) -> Bool {
        switch predicate.op {
        case .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual, .between:
            if predicate.numberTarget != nil {
                let nums = values.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if !nums.isEmpty {
                    return nums.contains { evalNumber($0, predicate: predicate) }
                }
            }
            return evalStrings(values, predicate: predicate)
        case .isTrue, .isFalse:
            let boolVal = values.contains { str in
                let lower = str.trimmingCharacters(in: .whitespaces).lowercased()
                return !lower.isEmpty && lower != "false" && lower != "0" && lower != "no"
            }
            return evalBool(boolVal, predicate: predicate)
        default:
            return evalStrings(values, predicate: predicate)
        }
    }

    private func evalStrings(
        _ rawValues: [String],
        predicate: CompiledPredicate
    ) -> Bool {
        let nonEmpty = rawValues.filter { !PlainText.isBlank($0) }
        // One value on its own is also what several joined would be, so asking twice is only needed for more.
        let joined = nonEmpty.count > 1 ? nonEmpty.joined(separator: "; ") : nil
        let value = predicate.rawValue

        switch predicate.op {
        case .isEmpty:
            return nonEmpty.isEmpty
        case .isNotEmpty:
            return !nonEmpty.isEmpty
        case .isTrue:
            return nonEmpty.contains { isTruthyString($0) }
        case .isFalse:
            return !nonEmpty.contains { isTruthyString($0) }
        case .equals:
            if nonEmpty.isEmpty { return value.isEmpty }
            return nonEmpty.contains { stringsEqualCI($0, value) } || joined.map { stringsEqualCI($0, value) } ?? false
        case .notEquals:
            if nonEmpty.isEmpty { return !value.isEmpty }
            return !(nonEmpty.contains { stringsEqualCI($0, value) } || joined.map { stringsEqualCI($0, value) } ?? false)
        case .contains:
            if value.isEmpty { return true }
            return nonEmpty.contains { containsCI($0, value) } || joined.map { containsCI($0, value) } ?? false
        case .notContains:
            if value.isEmpty { return false }
            return !(nonEmpty.contains { containsCI($0, value) } || joined.map { containsCI($0, value) } ?? false)
        case .startsWith:
            if value.isEmpty { return true }
            return nonEmpty.contains { hasPrefixCIDiacritic($0, prefix: value) }
        case .endsWith:
            if value.isEmpty { return true }
            return nonEmpty.contains { hasSuffixCIDiacritic($0, suffix: value) }
        case .regexMatches:
            guard let regex = predicate.compiledRegex else { return false }
            return nonEmpty.contains { matchesRegex(regex, text: $0) } || joined.map { matchesRegex(regex, text: $0) } ?? false
        case .regexNotMatches:
            guard let regex = predicate.compiledRegex else { return false }
            let matched = nonEmpty.contains { matchesRegex(regex, text: $0) } || joined.map { matchesRegex(regex, text: $0) } ?? false
            return !matched
        case .greaterThan:
            return nonEmpty.contains { $0.localizedStandardCompare(value) == .orderedDescending }
        case .greaterThanOrEqual:
            return nonEmpty.contains {
                let cmp = $0.localizedStandardCompare(value)
                return cmp == .orderedDescending || cmp == .orderedSame
            }
        case .lessThan:
            return nonEmpty.contains { $0.localizedStandardCompare(value) == .orderedAscending }
        case .lessThanOrEqual:
            return nonEmpty.contains {
                let cmp = $0.localizedStandardCompare(value)
                return cmp == .orderedAscending || cmp == .orderedSame
            }
        case .between:
            guard let upper = predicate.rawSecondary else { return false }
            return nonEmpty.contains {
                let c1 = $0.localizedStandardCompare(value)
                let c2 = $0.localizedStandardCompare(upper)
                return (c1 == .orderedDescending || c1 == .orderedSame) && (c2 == .orderedAscending || c2 == .orderedSame)
            }
        case .inLastDays, .notInLastDays:
            return false
        }
    }

    private func evalNumber(
        _ fieldValue: Double?,
        predicate: CompiledPredicate
    ) -> Bool {
        switch predicate.op {
        case .isEmpty:
            return fieldValue == nil
        case .isNotEmpty:
            return fieldValue != nil
        case .isTrue:
            return (fieldValue ?? 0) != 0
        case .isFalse:
            return (fieldValue ?? 0) == 0
        default:
            break
        }

        // "is not 1999" includes tracks without a year, as it does for text fields.
        guard let actual = fieldValue else { return predicate.op == .notEquals && predicate.numberTarget != nil }

        switch predicate.op {
        case .contains:
            return String(Int64(actual)).contains(predicate.trimmedValue)
        case .notContains:
            return !String(Int64(actual)).contains(predicate.trimmedValue)
        case .startsWith:
            return String(Int64(actual)).hasPrefix(predicate.trimmedValue)
        case .endsWith:
            return String(Int64(actual)).hasSuffix(predicate.trimmedValue)
        case .regexMatches:
            guard let regex = predicate.compiledRegex else { return false }
            return matchesRegex(regex, text: String(Int64(actual)))
        case .regexNotMatches:
            guard let regex = predicate.compiledRegex else { return false }
            return !matchesRegex(regex, text: String(Int64(actual)))
        default:
            break
        }

        guard let target = predicate.numberTarget else { return false }

        switch predicate.op {
        case .equals:
            return abs(actual - target) < 1e-9
        case .notEquals:
            return abs(actual - target) >= 1e-9
        case .greaterThan:
            return actual > target
        case .greaterThanOrEqual:
            return actual >= target
        case .lessThan:
            return actual < target
        case .lessThanOrEqual:
            return actual <= target
        case .between:
            guard let low = predicate.numberMin, let high = predicate.numberMax else {
                return false
            }
            return actual >= low && actual <= high
        case .contains, .notContains, .startsWith, .endsWith, .regexMatches, .regexNotMatches,
             .inLastDays, .notInLastDays, .isEmpty, .isNotEmpty, .isTrue, .isFalse:
            return false
        }
    }

    private func evalDate(
        _ fieldDate: Date?,
        predicate: CompiledPredicate
    ) -> Bool {
        switch predicate.op {
        case .isEmpty:
            return fieldDate == nil
        case .isNotEmpty:
            return fieldDate != nil
        case .isTrue:
            return fieldDate != nil
        case .isFalse:
            return fieldDate == nil
        case .inLastDays:
            guard let fieldDate, let cutoff = predicate.inLastDaysCutoff, let upper = predicate.inLastDaysUpper else {
                return false
            }
            return fieldDate >= cutoff && fieldDate <= upper
        case .notInLastDays:
            guard let cutoff = predicate.inLastDaysCutoff else {
                return false
            }
            guard let fieldDate else { return true }
            return fieldDate < cutoff
        default:
            break
        }

        guard let target = predicate.dateTarget else { return false }
        guard let actual = fieldDate else { return predicate.op == .notEquals }
        switch predicate.op {
        case .equals:
            if let end = predicate.dateTargetEnd { return actual >= target && actual < end }
            return abs(actual.timeIntervalSince(target)) < 86400.0 && predicate.calendar.isDate(actual, inSameDayAs: target)
        case .notEquals:
            if let end = predicate.dateTargetEnd { return actual < target || actual >= end }
            return !predicate.calendar.isDate(actual, inSameDayAs: target)
        case .greaterThan:
            if let end = predicate.dateTargetEnd { return actual >= end }
            return actual > target
        case .greaterThanOrEqual:
            return actual >= target
        case .lessThan:
            return actual < target
        case .lessThanOrEqual:
            if let end = predicate.dateTargetEnd { return actual < end }
            return actual <= target
        case .between:
            guard let low = predicate.dateMin, let high = predicate.dateMax else { return false }
            if let end = predicate.dateMaxEnd { return actual >= low && actual < end }
            return actual >= low && actual <= high
        default:
            return false
        }
    }

    private func evalBool(_ actual: Bool, predicate: CompiledPredicate) -> Bool {
        switch predicate.op {
        case .isTrue:
            return actual == true
        case .isFalse:
            return actual == false
        case .equals:
            return actual == predicate.boolTarget
        case .notEquals:
            return actual != predicate.boolTarget
        case .isEmpty:
            return !actual
        case .isNotEmpty:
            return actual
        default:
            return false
        }
    }

    // MARK: - String & Date Helpers

    private func isTruthyString(_ s: String) -> Bool {
        switch s.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "1", "on": return true
        default: return false
        }
    }

    private func stringsEqualCI(_ a: String, _ b: String) -> Bool {
        PlainText.equals(a, b) ?? (a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame)
    }

    private func containsCI(_ text: String, _ part: String) -> Bool {
        PlainText.contains(text, part) ?? (text.range(of: part, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
    }

    private func hasPrefixCIDiacritic(_ text: String, prefix: String) -> Bool {
        guard let range = text.range(of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) else {
            return false
        }
        return range.lowerBound == text.startIndex
    }

    private func hasSuffixCIDiacritic(_ text: String, suffix: String) -> Bool {
        guard let range = text.range(of: suffix, options: [.caseInsensitive, .diacriticInsensitive, .anchored, .backwards]) else {
            return false
        }
        return range.upperBound == text.endIndex
    }

    private func compileRegex(_ pattern: String) -> NSRegularExpression? {
        SmartRuleRegexCache.shared.regex(for: pattern)
    }

    private func matchesRegex(_ regex: NSRegularExpression, text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }

    /// A year or a day typed without a time covers all of it, so "on or before 1 June" includes 1 June.
    private func endOfTypedDate(_ raw: String, startingAt start: Date, timeZone: TimeZone) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        if trimmed.count == 4, Int(trimmed) != nil { return gregorian.date(byAdding: .year, value: 1, to: start) }
        guard Double(trimmed) == nil, !trimmed.contains(":") else { return nil }
        // Where the clocks change at midnight, a day can begin at one o'clock and still end at midnight.
        return gregorian.date(byAdding: .day, value: 1, to: start).map { gregorian.startOfDay(for: $0) }
    }

    private func parseDate(_ raw: String, timeZone: TimeZone) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 4, let year = Int(trimmed) {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = timeZone
            return gregorian.date(from: DateComponents(year: year, month: 1, day: 1))
        }
        if let epoch = Double(trimmed) {
            return Date(timeIntervalSince1970: epoch)
        }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: trimmed) {
            return d
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let written = formatter.date(from: trimmed) else { return nil }
        // The day is compared in local time, so it has to start at local midnight. The formatter finds no such day where the
        // clocks are put forward at midnight, but the calendar does.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: written)
        gregorian.timeZone = timeZone
        return gregorian.date(from: day).map { gregorian.startOfDay(for: $0) }
    }

    // MARK: - Sorting

    /// A random order that belongs to the seed: every item keeps its place among the others when some come or go.
    private static func drawn<Item>(_ items: [Item], seed: UInt64, by key: (Item) -> String) -> [Item] {
        items.map { item -> (UInt64, String, Item) in
            let name = key(item)
            // FNV-1a, because `hashValue` differs at every start.
            let hash = name.utf8.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
            var generator = SeededRandomGenerator(seed: seed ^ hash)
            return (generator.next(), name, item)
        }
        .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        .map(\.2)
    }

    private func sortTracks(
        _ tracks: [Track],
        by field: SmartSortField,
        ascending: Bool,
        randomSeed: UInt64?
    ) -> [Track] {
        if field == .random {
            guard let seed = randomSeed else { return tracks.shuffled() }
            return Self.drawn(tracks, seed: seed) { $0.id.uuidString }
        }

        let mainRanks = textKey(for: field).map { key in TextOrder.ranks(of: tracks.map(key)) }
        var albumRanks: [Int]?
        let order = tracks.indices.sorted { left, right in
            let result = mainRanks.map { compareComparable($0[left], $0[right]) } ?? compareNumbers(tracks[left], tracks[right], by: field)
            if result != .orderedSame {
                return ascending ? (result == .orderedAscending) : (result == .orderedDescending)
            }
            if albumRanks == nil { albumRanks = TextOrder.ranks(of: tracks.map(\.album)) }
            if let albumRanks, albumRanks[left] != albumRanks[right] { return albumRanks[left] < albumRanks[right] }
            return tieBreakInsideAlbum(tracks[left], tracks[right])
        }
        return order.map { tracks[$0] }
    }

    private func textKey(for field: SmartSortField) -> ((Track) -> String)? {
        switch field {
        case .title: { $0.sortTitle?.nonEmpty ?? $0.displayTitle }
        case .artist: { $0.sortArtist?.nonEmpty ?? $0.artistDisplay }
        case .album: { $0.sortAlbum?.nonEmpty ?? $0.album }
        case .albumArtist: { $0.sortAlbumArtist?.nonEmpty ?? $0.albumArtistDisplay }
        default: nil
        }
    }

    private func compareNumbers(_ lhs: Track, _ rhs: Track, by field: SmartSortField) -> ComparisonResult {
        switch field {
        case .year:
            return compareComparable(lhs.year ?? 0, rhs.year ?? 0)
        case .rating:
            return compareComparable(lhs.rating, rhs.rating)
        case .playCount:
            return compareComparable(lhs.playCount, rhs.playCount)
        case .skipCount:
            return compareComparable(lhs.skipCount, rhs.skipCount)
        case .dateAdded:
            return compareComparable(lhs.dateAdded, rhs.dateAdded)
        case .lastPlayed:
            let a = lhs.lastPlayed ?? .distantPast
            let b = rhs.lastPlayed ?? .distantPast
            return compareComparable(a, b)
        case .duration:
            return compareComparable(lhs.effectiveDurationSeconds, rhs.effectiveDurationSeconds)
        case .bitrate:
            return compareComparable(lhs.bitrateKbps, rhs.bitrateKbps)
        case .sampleRate:
            return compareComparable(lhs.sampleRate, rhs.sampleRate)
        case .title, .artist, .album, .albumArtist, .random:
            return .orderedSame
        }
    }

    private func compareComparable<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        if a < b { return .orderedAscending }
        if a > b { return .orderedDescending }
        return .orderedSame
    }

    private func tieBreakInsideAlbum(_ lhs: Track, _ rhs: Track) -> Bool {
        let d1 = lhs.discNumber ?? 1
        let d2 = rhs.discNumber ?? 1
        if d1 != d2 { return d1 < d2 }
        let t1 = lhs.trackNumber ?? Int.max
        let t2 = rhs.trackNumber ?? Int.max
        if t1 != t2 { return t1 < t2 }
        let titleCmp = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
        if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    // MARK: - Whole-Albums Mode & Limits

    private struct AlbumBucket {
        let key: String
        let albumName: String
        let albumArtist: String
        let tracks: [Track]

        var maxYear: Int { tracks.compactMap(\.year).max() ?? 0 }
        var avgRating: Double {
            guard !tracks.isEmpty else { return 0 }
            return Double(tracks.reduce(0) { $0 + $1.rating }) / Double(tracks.count)
        }
        var totalPlays: Int { tracks.reduce(0) { $0 + $1.playCount } }
        var totalSkips: Int { tracks.reduce(0) { $0 + $1.skipCount } }
        var maxDateAdded: Date { tracks.map(\.dateAdded).max() ?? .distantPast }
        var maxLastPlayed: Date { tracks.compactMap(\.lastPlayed).max() ?? .distantPast }
        var totalDuration: Double { tracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds } }
        var totalBytes: Int64 { tracks.reduce(0) { $0 + $1.fileSize } }
        var maxBitrate: Int { tracks.map(\.bitrateKbps).max() ?? 0 }
        var maxSampleRate: Int { tracks.map(\.sampleRate).max() ?? 0 }
    }

    private func albumGroupKey(for track: Track) -> String {
        let albumTrimmed = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if albumTrimmed.isEmpty {
            // Do not merge unrelated singles with blank album names into one giant album
            return "single|\(track.id.uuidString)"
        }
        let artist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(artist)|\(albumTrimmed.lowercased())"
    }

    private func evaluateWholeAlbums(
        matchedTracks: [Track],
        allEligibleTracks: [Track],
        playlist: SmartPlaylist,
        randomSeed: UInt64?
    ) -> [Track] {
        let matchedAlbumKeys = Set(matchedTracks.map { albumGroupKey(for: $0) })
        guard !matchedAlbumKeys.isEmpty else { return [] }

        var grouped: [String: [Track]] = [:]
        for track in allEligibleTracks {
            let key = albumGroupKey(for: track)
            if matchedAlbumKeys.contains(key) {
                grouped[key, default: []].append(track)
            }
        }

        var buckets: [AlbumBucket] = grouped.map { key, albumTracks in
            let ordered = albumTracks.sorted { a, b in
                let d1 = a.discNumber ?? 1
                let d2 = b.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                let t1 = a.trackNumber ?? Int.max
                let t2 = b.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                let cmp = a.displayTitle.localizedStandardCompare(b.displayTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return a.id.uuidString < b.id.uuidString
            }
            let first = ordered[0]
            return AlbumBucket(
                key: key,
                albumName: first.album,
                albumArtist: first.albumArtistDisplay,
                tracks: ordered
            )
        }

        if playlist.sortBy == .random {
            if let seed = randomSeed {
                buckets = Self.drawn(buckets, seed: seed, by: \.key)
            } else {
                buckets.shuffle()
            }
        } else {
            buckets.sort { lhs, rhs in
                let cmp = compareBuckets(lhs, rhs, by: playlist.sortBy)
                if cmp != .orderedSame {
                    return playlist.sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                }
                let albumCmp = lhs.albumName.localizedStandardCompare(rhs.albumName)
                if albumCmp != .orderedSame { return albumCmp == .orderedAscending }
                return lhs.key < rhs.key
            }
        }

        guard let limit = playlist.limit, limit.amount >= 0 else {
            return buckets.flatMap(\.tracks)
        }

        var output: [Track] = []
        var albumCount = 0
        var totalDuration = 0.0
        var totalBytes: Int64 = 0

        for bucket in buckets {
            switch limit.unit {
            case .albums:
                if albumCount + 1 > limit.amount { return output }
                output.append(contentsOf: bucket.tracks)
                albumCount += 1
            case .tracks:
                if output.count + bucket.tracks.count > limit.amount {
                    if output.isEmpty { continue }
                    return output
                }
                output.append(contentsOf: bucket.tracks)
            case .minutes:
                let maxSec = Double(limit.amount) * 60.0
                if totalDuration + bucket.totalDuration > maxSec {
                    if output.isEmpty { continue }
                    return output
                }
                output.append(contentsOf: bucket.tracks)
                totalDuration += bucket.totalDuration
            case .megabytes:
                let maxBytes = Self.byteLimit(limit.amount, unitBytes: 1_048_576)
                if totalBytes + bucket.totalBytes > maxBytes {
                    if output.isEmpty { continue }
                    return output
                }
                output.append(contentsOf: bucket.tracks)
                totalBytes += bucket.totalBytes
            case .gigabytes:
                let maxBytes = Self.byteLimit(limit.amount, unitBytes: 1_073_741_824)
                if totalBytes + bucket.totalBytes > maxBytes {
                    if output.isEmpty { continue }
                    return output
                }
                output.append(contentsOf: bucket.tracks)
                totalBytes += bucket.totalBytes
            }
        }

        return output
    }

    private func compareBuckets(_ lhs: AlbumBucket, _ rhs: AlbumBucket, by field: SmartSortField) -> ComparisonResult {
        switch field {
        case .title, .album:
            return lhs.albumName.localizedStandardCompare(rhs.albumName)
        case .artist, .albumArtist:
            return lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
        case .year:
            return compareComparable(lhs.maxYear, rhs.maxYear)
        case .rating:
            return compareComparable(lhs.avgRating, rhs.avgRating)
        case .playCount:
            return compareComparable(lhs.totalPlays, rhs.totalPlays)
        case .skipCount:
            return compareComparable(lhs.totalSkips, rhs.totalSkips)
        case .dateAdded:
            return compareComparable(lhs.maxDateAdded, rhs.maxDateAdded)
        case .lastPlayed:
            return compareComparable(lhs.maxLastPlayed, rhs.maxLastPlayed)
        case .duration:
            return compareComparable(lhs.totalDuration, rhs.totalDuration)
        case .bitrate:
            return compareComparable(lhs.maxBitrate, rhs.maxBitrate)
        case .sampleRate:
            return compareComparable(lhs.maxSampleRate, rhs.maxSampleRate)
        case .random:
            return .orderedSame
        }
    }

    /// A limit typed with too many digits means "no limit" instead of a number that does not fit.
    private static func byteLimit(_ amount: Int, unitBytes: Int64) -> Int64 {
        let (bytes, overflowed) = Int64(amount).multipliedReportingOverflow(by: unitBytes)
        return overflowed ? .max : bytes
    }

    private func applyTrackLimit(_ tracks: [Track], limit: SmartPlaylistLimit) -> [Track] {
        guard limit.amount > 0 else { return [] }
        switch limit.unit {
        case .tracks:
            return Array(tracks.prefix(limit.amount))
        case .albums:
            var seenAlbums = Set<String>()
            var result: [Track] = []
            for track in tracks {
                let key = albumGroupKey(for: track)
                if !seenAlbums.contains(key) {
                    if seenAlbums.count >= limit.amount {
                        break
                    }
                    seenAlbums.insert(key)
                }
                result.append(track)
            }
            return result
        case .minutes:
            let maxSeconds = Double(limit.amount) * 60.0
            var total = 0.0
            var result: [Track] = []
            for track in tracks {
                let dur = track.effectiveDurationSeconds
                if total + dur > maxSeconds {
                    // As with whole albums: one that is too long on its own does not keep the others out.
                    if result.isEmpty { continue }
                    break
                }
                result.append(track)
                total += dur
            }
            return result
        case .megabytes:
            let maxBytes = Self.byteLimit(limit.amount, unitBytes: 1_048_576)
            var total: Int64 = 0
            var result: [Track] = []
            for track in tracks {
                if total + track.fileSize > maxBytes {
                    if result.isEmpty { continue }
                    break
                }
                result.append(track)
                total += track.fileSize
            }
            return result
        case .gigabytes:
            let maxBytes = Self.byteLimit(limit.amount, unitBytes: 1_073_741_824)
            var total: Int64 = 0
            var result: [Track] = []
            for track in tracks {
                if total + track.fileSize > maxBytes {
                    if result.isEmpty { continue }
                    break
                }
                result.append(track)
                total += track.fileSize
            }
            return result
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class SmartRuleRegexCache: @unchecked Sendable {
    static let shared = SmartRuleRegexCache()
    private let lock = NSLock()
    private var cache: [String: NSRegularExpression] = [:]

    func regex(for pattern: String) -> NSRegularExpression? {
        lock.lock()
        if let existing = cache[pattern] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        lock.lock()
        if cache.count > 256 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[pattern] = compiled
        lock.unlock()
        return compiled
    }
}
