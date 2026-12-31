import Foundation
import os
import SonoKeepCore

// MARK: - Built-in EQ Presets

public extension EQPreset {
    /// Neighbouring bands add up, so each preamp cancels the highest point of the combined curve, not of one slider.
    static let builtIns: [EQPreset] = [
        EQPreset(
            id: "flat",
            name: String(localized: "Flat"),
            preampDb: 0.0,
            graphicGainsDb: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            isBuiltIn: true
        ),
        EQPreset(
            id: "acoustic",
            name: String(localized: "Acoustic"),
            preampDb: -3.4,
            graphicGainsDb: [2.5, 2.0, 1.5, 0.5, 1.0, 1.5, 2.0, 2.5, 2.0, 1.5],
            isBuiltIn: true
        ),
        EQPreset(
            id: "bass_boost",
            name: String(localized: "Bass Boost"),
            preampDb: -7.2,
            graphicGainsDb: [6.0, 5.0, 3.5, 1.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            isBuiltIn: true
        ),
        EQPreset(
            id: "classical",
            name: String(localized: "Classical"),
            preampDb: -3.6,
            graphicGainsDb: [3.0, 2.0, 1.0, 0.0, -0.5, -0.5, 0.0, 1.5, 2.5, 3.0],
            isBuiltIn: true
        ),
        EQPreset(
            id: "electronic",
            name: String(localized: "Electronic"),
            preampDb: -5.5,
            graphicGainsDb: [4.5, 3.5, 1.5, 0.0, -1.5, 0.5, 1.5, 3.0, 4.0, 4.5],
            isBuiltIn: true
        ),
        EQPreset(
            id: "jazz",
            name: String(localized: "Jazz"),
            preampDb: -3.2,
            graphicGainsDb: [2.0, 1.5, 0.5, 1.5, -1.0, -1.0, 0.5, 1.5, 2.5, 2.0],
            isBuiltIn: true
        ),
        EQPreset(
            id: "late_night",
            name: String(localized: "Late Night"),
            preampDb: -4.1,
            graphicGainsDb: [3.5, 2.5, 1.5, 0.5, 0.0, 0.0, 0.5, 1.5, 2.5, 3.0],
            isBuiltIn: true
        ),
        EQPreset(
            id: "vocal_clarity",
            name: String(localized: "Vocal Clarity"),
            preampDb: -4.7,
            graphicGainsDb: [-2.0, -1.5, -0.5, 0.5, 2.0, 3.5, 3.5, 2.0, 0.5, -0.5],
            isBuiltIn: true
        ),
        EQPreset(
            id: "warm_studio",
            name: String(localized: "Warm Studio"),
            preampDb: -3.3,
            graphicGainsDb: [2.0, 2.5, 2.0, 1.0, 0.0, -0.5, -1.0, -1.5, -2.0, -2.5],
            isBuiltIn: true
        ),
        EQPreset(
            id: "treble_boost",
            name: String(localized: "Treble Boost"),
            preampDb: -6.9,
            graphicGainsDb: [0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.5, 4.0, 5.0, 5.5],
            isBuiltIn: true
        )
    ]

    static func builtIn(id: String) -> EQPreset? {
        builtIns.first { $0.id == id }
    }
}

// MARK: - Built-in Headphone Profiles & AutoEQ Parser

/// Thread-safe in-memory registry for imported/custom AutoEQ `HeadphoneProfile` instances.
/// Persisted `custom-headphone-profiles.json` is loaded at most once off `@MainActor`.
private final class CustomHeadphoneProfileRegistry: @unchecked Sendable {
    static let shared = CustomHeadphoneProfileRegistry()
    private let lock = NSLock()
    private let diskQueue = DispatchQueue(label: "audio.sonokeep.audio.headphoneprofiles", qos: .utility)
    private var profiles: [String: HeadphoneProfile] = [:]
    private var hasLoadedFromDisk: Bool = false
    private var isLoadingFromDisk: Bool = false
    private var pendingCompletions: [@Sendable () -> Void] = []

    func register(_ profile: HeadphoneProfile) {
        lock.lock()
        profiles[profile.id] = profile
        lock.unlock()
    }

    func register(_ list: [HeadphoneProfile]) {
        lock.lock()
        for profile in list {
            profiles[profile.id] = profile
        }
        lock.unlock()
    }

    func profile(id: String) -> HeadphoneProfile? {
        lock.lock()
        defer { lock.unlock() }
        return profiles[id]
    }

    func preloadFromDiskAsync(completion: (@Sendable () -> Void)? = nil) {
        lock.lock()
        if hasLoadedFromDisk {
            lock.unlock()
            completion?()
            return
        }
        if let completion {
            pendingCompletions.append(completion)
        }
        if isLoadingFromDisk {
            lock.unlock()
            return
        }
        isLoadingFromDisk = true
        lock.unlock()

        diskQueue.async { [weak self] in
            guard let self else { return }
            let loaded = Self.readPersistedProfilesFromDisk()
            self.lock.lock()
            for p in loaded where self.profiles[p.id] == nil {
                self.profiles[p.id] = p
            }
            self.hasLoadedFromDisk = true
            self.isLoadingFromDisk = false
            let completions = self.pendingCompletions
            self.pendingCompletions.removeAll()
            self.lock.unlock()

            for cb in completions {
                cb()
            }
        }
    }

    /// Loads persisted profiles synchronously ONLY when already off the main thread.
    /// On the main thread, kicks off a one-shot background load so `@MainActor` never blocks on disk I/O.
    func resolveFromDiskIfNeeded(id: String) -> HeadphoneProfile? {
        lock.lock()
        if hasLoadedFromDisk {
            let found = profiles[id]
            lock.unlock()
            return found
        }
        lock.unlock()

        if Thread.isMainThread {
            preloadFromDiskAsync()
            return nil
        }

        let loaded = Self.readPersistedProfilesFromDisk()
        lock.lock()
        for p in loaded where profiles[p.id] == nil {
            profiles[p.id] = p
        }
        hasLoadedFromDisk = true
        let found = profiles[id]
        lock.unlock()
        return found
    }

    private static func readPersistedProfilesFromDisk() -> [HeadphoneProfile] {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return []
        }
        var results: [HeadphoneProfile] = []
        for folder in ["SonoKeep", "MusicBee"] {
            let url = appSupport
                .appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent("custom-headphone-profiles.json")
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([HeadphoneProfile].self, from: data) {
                results.append(contentsOf: decoded)
            }
        }
        return results
    }
}

public extension HeadphoneProfile {
    /// Copies of entries in the bundled AutoEQ catalogue, under ids that saved settings already use.
    static let builtIns: [HeadphoneProfile] = [
        // autoeq:oratory1990:over-ear:sennheiser-hd-650
        HeadphoneProfile(
            id: "sennheiser-hd650",
            name: "Sennheiser HD 650",
            manufacturer: "Sennheiser",
            preampDb: -6.1,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 6.4, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 8800, gainDb: 5.1, q: 1.42, filterType: .peaking),
                EQBand(frequencyHz: 118, gainDb: -3.1, q: 0.5, filterType: .peaking),
                EQBand(frequencyHz: 37, gainDb: 0.7, q: 3.96, filterType: .peaking),
                EQBand(frequencyHz: 3169, gainDb: -1.7, q: 3.89, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -2.1, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 1227, gainDb: -1.2, q: 2.53, filterType: .peaking),
                EQBand(frequencyHz: 2055, gainDb: 1.2, q: 3.23, filterType: .peaking),
                EQBand(frequencyHz: 587, gainDb: 0.4, q: 1.19, filterType: .peaking),
                EQBand(frequencyHz: 5332, gainDb: -1.1, q: 5.75, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:sennheiser-hd-600
        HeadphoneProfile(
            id: "sennheiser-hd600",
            name: "Sennheiser HD 600",
            manufacturer: "Sennheiser",
            preampDb: -6.3,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 6.5, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 125, gainDb: -2.7, q: 0.55, filterType: .peaking),
                EQBand(frequencyHz: 8445, gainDb: 3.3, q: 1.61, filterType: .peaking),
                EQBand(frequencyHz: 522, gainDb: 0.7, q: 1.02, filterType: .peaking),
                EQBand(frequencyHz: 1298, gainDb: -1.2, q: 2.14, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -3.1, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 3158, gainDb: -1.8, q: 3.67, filterType: .peaking),
                EQBand(frequencyHz: 2166, gainDb: 0.9, q: 3.32, filterType: .peaking),
                EQBand(frequencyHz: 6639, gainDb: 2.2, q: 5.82, filterType: .peaking),
                EQBand(frequencyHz: 5433, gainDb: -1.2, q: 5.7, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:sennheiser-hd-800-s
        HeadphoneProfile(
            id: "sennheiser-hd800s",
            name: "Sennheiser HD 800S",
            manufacturer: "Sennheiser",
            preampDb: -6.2,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 6.6, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 142, gainDb: -2.3, q: 0.3, filterType: .peaking),
                EQBand(frequencyHz: 1959, gainDb: 2.5, q: 0.88, filterType: .peaking),
                EQBand(frequencyHz: 5679, gainDb: -4.4, q: 4.36, filterType: .peaking),
                EQBand(frequencyHz: 212, gainDb: -0.5, q: 2.36, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -4.3, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 1043, gainDb: -1, q: 2.89, filterType: .peaking),
                EQBand(frequencyHz: 1445, gainDb: 1, q: 3.43, filterType: .peaking),
                EQBand(frequencyHz: 2640, gainDb: -0.9, q: 4.01, filterType: .peaking),
                EQBand(frequencyHz: 3421, gainDb: 1.3, q: 5.47, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:apple-airpods-max
        HeadphoneProfile(
            id: "apple-airpods-max",
            name: "Apple AirPods Max",
            manufacturer: "Apple",
            preampDb: -4.7,
            bands: [
                EQBand(frequencyHz: 105, gainDb: -3, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 7273, gainDb: 3.6, q: 2.41, filterType: .peaking),
                EQBand(frequencyHz: 218, gainDb: -2.9, q: 1.41, filterType: .peaking),
                EQBand(frequencyHz: 1031, gainDb: -3.2, q: 0.99, filterType: .peaking),
                EQBand(frequencyHz: 3185, gainDb: 3.1, q: 0.56, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -5.5, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 9508, gainDb: 2.7, q: 2.2, filterType: .peaking),
                EQBand(frequencyHz: 66, gainDb: 0.6, q: 1.65, filterType: .peaking),
                EQBand(frequencyHz: 4045, gainDb: 2.1, q: 5.82, filterType: .peaking),
                EQBand(frequencyHz: 4834, gainDb: -1.8, q: 6, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:sony-wh-1000xm5
        HeadphoneProfile(
            id: "sony-wh1000xm5",
            name: "Sony WH-1000XM5",
            manufacturer: "Sony",
            preampDb: -6.2,
            bands: [
                EQBand(frequencyHz: 105, gainDb: -3.2, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 2448, gainDb: 6.9, q: 2.46, filterType: .peaking),
                EQBand(frequencyHz: 173, gainDb: -5.6, q: 0.96, filterType: .peaking),
                EQBand(frequencyHz: 3028, gainDb: -5.4, q: 2.03, filterType: .peaking),
                EQBand(frequencyHz: 1327, gainDb: 3.3, q: 0.58, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: 4.9, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 6110, gainDb: -2.3, q: 5.81, filterType: .peaking),
                EQBand(frequencyHz: 875, gainDb: -1.2, q: 4.07, filterType: .peaking),
                EQBand(frequencyHz: 1197, gainDb: 1, q: 3.28, filterType: .peaking),
                EQBand(frequencyHz: 63, gainDb: 0.4, q: 2.13, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:beyerdynamic-dt-1990-balanced-earpads (balanced earpads)
        HeadphoneProfile(
            id: "beyerdynamic-dt1990-pro",
            name: "Beyerdynamic DT 1990 Pro",
            manufacturer: "Beyerdynamic",
            preampDb: -4.8,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 3.3, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 206, gainDb: -3.8, q: 0.38, filterType: .peaking),
                EQBand(frequencyHz: 2099, gainDb: 2.5, q: 2.08, filterType: .peaking),
                EQBand(frequencyHz: 787, gainDb: 3.3, q: 0.75, filterType: .peaking),
                EQBand(frequencyHz: 4397, gainDb: 4.2, q: 4.53, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -5.2, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 7240, gainDb: -2.1, q: 3.48, filterType: .peaking),
                EQBand(frequencyHz: 54, gainDb: -0.4, q: 1.48, filterType: .peaking),
                EQBand(frequencyHz: 85, gainDb: 0.6, q: 2.98, filterType: .peaking),
                EQBand(frequencyHz: 4716, gainDb: 1, q: 5.98, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:hifiman-sundara-post-2020-earpads (earpads since 2020)
        HeadphoneProfile(
            id: "hifiman-sundara",
            name: "HiFiMAN Sundara",
            manufacturer: "HiFiMAN",
            preampDb: -6.6,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 8.9, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 56, gainDb: -4.5, q: 0.4, filterType: .peaking),
                EQBand(frequencyHz: 971, gainDb: -1.8, q: 1.62, filterType: .peaking),
                EQBand(frequencyHz: 2115, gainDb: 2.1, q: 2.21, filterType: .peaking),
                EQBand(frequencyHz: 8270, gainDb: 1.4, q: 0.96, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -3.1, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 246, gainDb: -0.6, q: 1.21, filterType: .peaking),
                EQBand(frequencyHz: 128, gainDb: 0.7, q: 1.44, filterType: .peaking),
                EQBand(frequencyHz: 59, gainDb: -0.6, q: 2.26, filterType: .peaking),
                EQBand(frequencyHz: 35, gainDb: 0.2, q: 1.56, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:audio-technica-ath-m50x
        HeadphoneProfile(
            id: "audio-technica-ath-m50x",
            name: "Audio-Technica ATH-M50x",
            manufacturer: "Audio-Technica",
            preampDb: -3.1,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 0.6, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 156, gainDb: -5.2, q: 0.73, filterType: .peaking),
                EQBand(frequencyHz: 326, gainDb: 5.3, q: 1.59, filterType: .peaking),
                EQBand(frequencyHz: 7077, gainDb: 2.8, q: 2.22, filterType: .peaking),
                EQBand(frequencyHz: 3483, gainDb: 2.1, q: 5.82, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -4.1, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 45, gainDb: -1.1, q: 1.9, filterType: .peaking),
                EQBand(frequencyHz: 66, gainDb: 1.4, q: 3.59, filterType: .peaking),
                EQBand(frequencyHz: 787, gainDb: -0.5, q: 1.79, filterType: .peaking),
                EQBand(frequencyHz: 1640, gainDb: 0.9, q: 3.41, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:oratory1990:over-ear:focal-clear
        HeadphoneProfile(
            id: "focal-clear",
            name: "Focal Clear",
            manufacturer: "Focal",
            preampDb: -5.8,
            bands: [
                EQBand(frequencyHz: 105, gainDb: 7.3, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 8789, gainDb: 4.5, q: 1.48, filterType: .peaking),
                EQBand(frequencyHz: 1236, gainDb: -3.8, q: 2.26, filterType: .peaking),
                EQBand(frequencyHz: 73, gainDb: -3.6, q: 0.36, filterType: .peaking),
                EQBand(frequencyHz: 4557, gainDb: 3.8, q: 4.14, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -1.6, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 2219, gainDb: 2, q: 3.33, filterType: .peaking),
                EQBand(frequencyHz: 3136, gainDb: -1.1, q: 3.33, filterType: .peaking),
                EQBand(frequencyHz: 1563, gainDb: -0.9, q: 4.71, filterType: .peaking),
                EQBand(frequencyHz: 5934, gainDb: -0.8, q: 6, filterType: .peaking)
            ],
            source: "AutoEQ · oratory1990"
        ),

        // autoeq:hypethesonics:gras-ra0045-in-ear:apple-airpods-pro-2
        HeadphoneProfile(
            id: "apple-airpods-pro-2",
            name: "Apple AirPods Pro 2",
            manufacturer: "Apple",
            preampDb: -3.1,
            bands: [
                EQBand(frequencyHz: 105, gainDb: -1.2, q: 0.7, filterType: .lowShelf),
                EQBand(frequencyHz: 302, gainDb: -1.7, q: 0.51, filterType: .peaking),
                EQBand(frequencyHz: 2374, gainDb: 3.1, q: 2.32, filterType: .peaking),
                EQBand(frequencyHz: 75, gainDb: 3.3, q: 1.05, filterType: .peaking),
                EQBand(frequencyHz: 5218, gainDb: 2.5, q: 2.96, filterType: .peaking),
                EQBand(frequencyHz: 10000, gainDb: -0.2, q: 0.7, filterType: .highShelf),
                EQBand(frequencyHz: 6854, gainDb: -0.6, q: 6, filterType: .peaking),
                EQBand(frequencyHz: 428, gainDb: -0.6, q: 4.23, filterType: .peaking),
                EQBand(frequencyHz: 314, gainDb: 0.4, q: 3.61, filterType: .peaking),
                EQBand(frequencyHz: 978, gainDb: 0.4, q: 4.91, filterType: .peaking)
            ],
            source: "AutoEQ · HypetheSonics (GRAS RA0045)"
        )
    ]

    static func builtIn(id: String) -> HeadphoneProfile? {
        builtIns.first { $0.id == id }
    }

    /// Registers a custom or imported AutoEQ profile so `HeadphoneProfile.resolve(id:)` can locate it.
    static func registerCustom(_ profile: HeadphoneProfile) {
        CustomHeadphoneProfileRegistry.shared.register(profile)
    }

    /// Registers multiple custom or imported AutoEQ profiles.
    static func registerCustom(_ profiles: [HeadphoneProfile]) {
        CustomHeadphoneProfileRegistry.shared.register(profiles)
    }

    /// Preloads persisted `custom-headphone-profiles.json` asynchronously off `@MainActor` (cached once in memory).
    static func preloadCustomProfilesAsync(completion: (@Sendable () -> Void)? = nil) {
        CustomHeadphoneProfileRegistry.shared.preloadFromDiskAsync(completion: completion)
    }

    /// Resolves a headphone profile by ID across explicit `customProfiles`, in-memory imported/registered
    /// AutoEQ profiles, built-in profiles, the bundled 8,850-profile offline AutoEQ catalog,
    /// and cached persisted `custom-headphone-profiles.json`.
    static func resolve(id: String, customProfiles: [String: HeadphoneProfile] = [:]) -> HeadphoneProfile? {
        if let local = customProfiles[id] {
            return local
        }
        if let registered = CustomHeadphoneProfileRegistry.shared.profile(id: id) {
            return registered
        }
        if let builtIn = builtIn(id: id) {
            return builtIn
        }
        if let catalogProfile = AutoEQCatalog.shared.profile(id: id) {
            return catalogProfile
        }
        return CustomHeadphoneProfileRegistry.shared.resolveFromDiskIfNeeded(id: id)
    }

    /// Reads an AutoEQ or EqualizerAPO text file into a `HeadphoneProfile`. What each line means is decided in
    /// `EqualizerAPOCodec`, whose `warnings` name what could not be used.
    static func parseAutoEQText(_ text: String, name: String) -> HeadphoneProfile? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profileName = trimmedName.isEmpty ? String(localized: "Imported Headphone Profile") : trimmedName
        let parsed = EqualizerAPOCodec.parse(text)
        guard !parsed.bands.isEmpty else { return nil }

        let slug = profileName
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { acc, ch in
                if ch == "-", acc.last == "-" { return }
                acc.append(ch)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))

        let manufacturer = inferManufacturer(from: profileName)
        let profile = HeadphoneProfile(
            id: "autoeq-\(slug.isEmpty ? UUID().uuidString.lowercased() : slug)",
            name: profileName,
            manufacturer: manufacturer,
            preampDb: parsed.preampDb,
            bands: parsed.bands,
            source: String(localized: "AutoEQ Import")
        )
        registerCustom(profile)
        return profile
    }

    private static func inferManufacturer(from name: String) -> String {
        let multiWordBrands = [
            "Audio-Technica", "Dan Clark Audio", "Campfire Audio",
            "Final Audio", "64 Audio", "Moondrop", "Meze Audio",
            "Bang & Olufsen", "Bowers & Wilkins", "Master & Dynamic"
        ]
        for brand in multiWordBrands {
            if name.lowercased().hasPrefix(brand.lowercased()) {
                return brand
            }
        }
        return name.split(separator: " ").first.map(String.init) ?? "Custom"
    }
}

// MARK: - Lock-Free Real-Time Equalizer DSP

/// A fade from 0 to 1 without a corner at either end. The corners of a straight fade are themselves a faint tick.
@inline(__always)
func roundedFade(_ position: Float) -> Float {
    position * position * (3 - 2 * position)
}

/// Real-time stereo Equalizer DSP combining:
/// - 10-band graphic EQ (`31..16000 Hz`)
/// - Arbitrary parametric EQ bands
/// - Active `HeadphoneProfile` correction bands
/// - Master preamp (plus active headphone profile preamp)
///
/// Updates from the UI/main thread stage new coefficients into a pre-allocated slot,
/// and the audio render thread adopts updates via non-blocking `os_unfair_lock_trylock`
/// with zero heap allocations and in-place coefficient updates (no clicks/pops while dragging sliders).
public final class EqualizerDSP: @unchecked Sendable {
    public static let maxActiveBands = 192
    public static let graphicBandCount = 10
    public static let graphicBandQ = 1.4142135623730951
    private static let dryScratchCapacity = 4096
    private static let simdTileCapacity = 512
    private static let bypassCrossfadeSeconds = 0.015
    private static let coefficientSmoothingSeconds = 0.010
    /// Coefficients that change by more than this at 48 kHz fade instead of moving. Twice the rate halves the distance
    /// between two bass filters, so the limit goes down with it.
    private static let largestCoefficientStep = 0.05

    private struct StagedBand {
        var coefficients: BiquadCoefficients = .identity
        var filterType: EQFilterType = .peaking
    }

    private final class StagingSlot {
        var version: UInt64 = 0
        var isEnabled: Bool = false
        var isProtected: Bool = false
        var sampleRate: Double = 44100.0
        var preampLinear: Float = 1.0
        var bandCount: Int = 0
        var bands: [StagedBand] = Array(repeating: StagedBand(), count: EqualizerDSP.maxActiveBands)
        var isEffectivelyActive: Bool = false
        var isEqualizerActive: Bool = false
        var isHeadphoneCorrectionActive: Bool = false
    }

    // Configuration state protected by configLock (for writers & queries)
    private var configLock = os_unfair_lock_s()
    private var _isEnabled: Bool = false
    private var _isProtectedBypassed: Bool = false
    private var _isComparing: Bool = false
    private var _sampleRate: Double = 44100.0
    private var _preampDb: Double = 0.0
    private var _graphicGainsDb: [Double] = Array(repeating: 0.0, count: 10)
    private var _parametricBands: [EQBand] = []
    private var _headphoneProfile: HeadphoneProfile? = nil
    private var _activePresetName: String? = nil
    private var _onConfigurationChanged: (@Sendable () -> Void)? = nil

    // Non-blocking handoff slot between writer and real-time audio thread
    private var stagingLock = os_unfair_lock_s()
    private let staged = StagingSlot()

    // Audio-thread-exclusive state (pre-allocated once at init -> zero real-time allocations!)
    private var audioVersion: UInt64 = 0
    private var audioEnabled: Bool = false
    private var audioSampleRate: Double = 44100.0
    private var audioBandCount: Int = 0
    private var audioFilters: [StereoBiquadFilter]
    private var audioFilterTypes: [EQFilterType]
    private var currentPreampLinear: Float = 1.0
    private var targetPreampLinear: Float = 1.0
    private var bypassMix: Float = 0.0
    private var targetBypassMix: Float = 0.0
    private var dryScratchL: [Float]
    private var dryScratchR: [Float]
    private var simdTile: [SIMD2<Double>]
    private var pendingReset: Bool = false
    private var preampRampStart: Float = 1.0
    private var preampRampFrames: Int = 1
    private var preampRampFramesLeft: Int = 0
    // The filters before a large change (another filter type, a band more or less, another headphone). They play on
    // while the new ones fade in, because moving coefficients that far within a few milliseconds is heard as a tick.
    private var leavingFilters: [StereoBiquadFilter]
    private var leavingBandCount: Int = 0
    private var leavingPreampLinear: Float = 1.0
    private var leavingScratchL: [Float]
    private var leavingScratchR: [Float]
    /// Share of the new filters; 1 when no change is under way.
    private var changeMix: Float = 1.0

    public init(sampleRate: Double = 44100.0) {
        let sr = max(8000.0, sampleRate)
        self._sampleRate = sr
        self.audioSampleRate = sr
        self.audioFilters = Array(repeating: StereoBiquadFilter(), count: Self.maxActiveBands)
        self.audioFilterTypes = Array(repeating: .peaking, count: Self.maxActiveBands)
        self.dryScratchL = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        self.dryScratchR = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        self.simdTile = Array(repeating: .zero, count: Self.simdTileCapacity)
        self.leavingFilters = Array(repeating: StereoBiquadFilter(), count: Self.maxActiveBands)
        self.leavingScratchL = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        self.leavingScratchR = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        rebuildAndPublishLocked()
    }

    // MARK: - Thread-Safe Properties

    /// Optional callback invoked (outside internal locks) whenever EQ or headphone profile settings change.
    public var onConfigurationChanged: (@Sendable () -> Void)? {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _onConfigurationChanged
        }
        set {
            os_unfair_lock_lock(&configLock)
            _onConfigurationChanged = newValue
            os_unfair_lock_unlock(&configLock)
        }
    }

    /// Name of the most recently applied EQ preset, if any.
    public var activePresetName: String? {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return _activePresetName
    }

    /// Lock-free audio-thread active check for post-DSP limiter gating (only call from the real-time render thread).
    internal var isAudioThreadActive: Bool {
        audioEnabled || bypassMix > 1e-6 || abs(currentPreampLinear - 1.0) > 1e-5
    }

    /// Internal inspection helpers for verifying stable graphic band slots in unit tests.
    internal var stagedBandCount: Int {
        os_unfair_lock_lock(&stagingLock)
        defer { os_unfair_lock_unlock(&stagingLock) }
        return staged.bandCount
    }

    internal func stagedSlotCoefficients(at index: Int) -> BiquadCoefficients {
        os_unfair_lock_lock(&stagingLock)
        defer { os_unfair_lock_unlock(&stagingLock) }
        guard index >= 0 && index < staged.bands.count else { return .identity }
        return staged.bands[index].coefficients
    }

    /// Bypasses all EQ bands AND headphone correction profiles during Protected Output (Bit-Perfect Exclusive / DoP)
    /// without mutating the user's saved `isEnabled` or `headphoneProfile` settings.
    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&configLock)
        if _isProtectedBypassed == bypassed {
            os_unfair_lock_unlock(&configLock)
            return
        }
        _isProtectedBypassed = bypassed
        rebuildAndPublishLocked()
        os_unfair_lock_unlock(&configLock)
    }

    /// Plays without equalizer and headphone correction, but as loud as with them, so an A/B comparison is not won by
    /// the louder side. Changes no setting.
    public var isComparing: Bool {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _isComparing
        }
        set {
            os_unfair_lock_lock(&configLock)
            let isChange = _isComparing != newValue
            if isChange {
                _isComparing = newValue
                rebuildAndPublishLocked()
            }
            let cb = isChange ? _onConfigurationChanged : nil
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var isEnabled: Bool {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _isEnabled
        }
        set {
            os_unfair_lock_lock(&configLock)
            if _isEnabled == newValue {
                os_unfair_lock_unlock(&configLock)
                return
            }
            _isEnabled = newValue
            rebuildAndPublishLocked()
            let cb = _onConfigurationChanged
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var sampleRate: Double {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _sampleRate
        }
        set {
            let clamped = max(8000.0, newValue)
            var cb: (@Sendable () -> Void)?
            os_unfair_lock_lock(&configLock)
            if abs(_sampleRate - clamped) > 0.5 {
                _sampleRate = clamped
                rebuildAndPublishLocked()
                cb = _onConfigurationChanged
            }
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var preampDb: Double {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _preampDb
        }
        set {
            os_unfair_lock_lock(&configLock)
            _preampDb = newValue
            _preampGraphicVersion &+= 1
            rebuildAndPublishLocked()
            let cb = _onConfigurationChanged
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var graphicGainsDb: [Double] {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _graphicGainsDb
        }
        set {
            os_unfair_lock_lock(&configLock)
            var normalized = Array(repeating: 0.0, count: 10)
            for i in 0..<min(10, newValue.count) {
                normalized[i] = newValue[i]
            }
            _graphicGainsDb = normalized
            _preampGraphicVersion &+= 1
            rebuildAndPublishLocked()
            let cb = _onConfigurationChanged
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var parametricBands: [EQBand] {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _parametricBands
        }
        set {
            os_unfair_lock_lock(&configLock)
            _parametricBands = newValue
            _parametricVersion &+= 1
            rebuildAndPublishLocked()
            let cb = _onConfigurationChanged
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    public var headphoneProfile: HeadphoneProfile? {
        get {
            os_unfair_lock_lock(&configLock)
            defer { os_unfair_lock_unlock(&configLock) }
            return _headphoneProfile
        }
        set {
            if let profile = newValue {
                HeadphoneProfile.registerCustom(profile)
            }
            os_unfair_lock_lock(&configLock)
            _headphoneProfile = newValue
            rebuildAndPublishLocked()
            let cb = _onConfigurationChanged
            os_unfair_lock_unlock(&configLock)
            cb?()
        }
    }

    /// Atomically captured EQ configuration and revision snapshot (taken under a single `configLock`
    /// without clamping unclamped imported graphic/preamp values).
    public struct AtomicConfigurationSnapshot: Sendable, Equatable {
        public let isEnabled: Bool
        public let sampleRate: Double
        public let preampDb: Double
        public let graphicGainsDb: [Double]
        public let parametricBands: [EQBand]
        public let headphoneProfile: HeadphoneProfile?
        public let version: UInt64

        public init(
            isEnabled: Bool,
            sampleRate: Double,
            preampDb: Double,
            graphicGainsDb: [Double],
            parametricBands: [EQBand],
            headphoneProfile: HeadphoneProfile?,
            version: UInt64
        ) {
            self.isEnabled = isEnabled
            self.sampleRate = sampleRate
            self.preampDb = preampDb
            self.graphicGainsDb = graphicGainsDb
            self.parametricBands = parametricBands
            self.headphoneProfile = headphoneProfile
            self.version = version
        }
    }

    private var _configVersion: UInt64 = 0
    private var _parametricVersion: UInt64 = 0
    private var _preampGraphicVersion: UInt64 = 0

    /// Monotonic DSP configuration revision incremented on every mutation or preset application.
    public var configurationVersion: UInt64 {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return _configVersion
    }

    /// Monotonic revision incremented only when parametric bands are mutated or replaced (preset/full update).
    public var parametricVersion: UInt64 {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return _parametricVersion
    }

    /// Monotonic revision incremented only when preamp or graphic gains are mutated or replaced (preset/full update).
    public var preampGraphicVersion: UInt64 {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return _preampGraphicVersion
    }

    /// Captures all staged EQ configuration fields and the monotonic revision under one lock.
    public func captureAtomicConfiguration() -> AtomicConfigurationSnapshot {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return AtomicConfigurationSnapshot(
            isEnabled: _isEnabled,
            sampleRate: _sampleRate,
            preampDb: _preampDb,
            graphicGainsDb: _graphicGainsDb,
            parametricBands: _parametricBands,
            headphoneProfile: _headphoneProfile,
            version: _configVersion
        )
    }

    /// True if EQ or a Headphone Profile is actively modifying the signal (used by SignalPath & bit-perfect bypass).
    public var isEffectivelyActive: Bool {
        os_unfair_lock_lock(&stagingLock)
        defer { os_unfair_lock_unlock(&stagingLock) }
        return staged.isEffectivelyActive
    }

    /// True if the equalizer itself (bands or preamp) changes the sound, whatever the headphone correction does.
    public var isEqualizerActive: Bool {
        os_unfair_lock_lock(&stagingLock)
        defer { os_unfair_lock_unlock(&stagingLock) }
        return staged.isEqualizerActive
    }

    /// True if the headphone correction changes the sound; it also works with the equalizer switched off.
    public var isHeadphoneCorrectionActive: Bool {
        os_unfair_lock_lock(&stagingLock)
        defer { os_unfair_lock_unlock(&stagingLock) }
        return staged.isHeadphoneCorrectionActive
    }

    // MARK: - Batch Updates

    public func setGraphicGain(bandIndex: Int, gainDb: Double) {
        guard (0..<10).contains(bandIndex) else { return }
        os_unfair_lock_lock(&configLock)
        _graphicGainsDb[bandIndex] = gainDb
        _preampGraphicVersion &+= 1
        rebuildAndPublishLocked()
        let cb = _onConfigurationChanged
        os_unfair_lock_unlock(&configLock)
        cb?()
    }

    public func apply(preset: EQPreset) {
        var normalized = Array(repeating: 0.0, count: 10)
        for i in 0..<min(10, preset.graphicGainsDb.count) {
            normalized[i] = preset.graphicGainsDb[i]
        }
        os_unfair_lock_lock(&configLock)
        if _activePresetName == preset.name,
           _preampDb == preset.preampDb,
           _graphicGainsDb == normalized,
           _parametricBands == preset.parametricBands {
            os_unfair_lock_unlock(&configLock)
            return
        }
        _activePresetName = preset.name
        _preampDb = preset.preampDb
        _graphicGainsDb = normalized
        _parametricBands = preset.parametricBands
        _preampGraphicVersion &+= 1
        _parametricVersion &+= 1
        rebuildAndPublishLocked()
        let cb = _onConfigurationChanged
        os_unfair_lock_unlock(&configLock)
        cb?()
    }

    /// Atomically applies an optional preset and enabled flag under one lock and single biquad rebuild.
    public func apply(preset: EQPreset?, enabled: Bool) {
        var normalized: [Double]?
        if let preset {
            var arr = Array(repeating: 0.0, count: 10)
            for i in 0..<min(10, preset.graphicGainsDb.count) {
                arr[i] = preset.graphicGainsDb[i]
            }
            normalized = arr
        }
        os_unfair_lock_lock(&configLock)
        var changed = false
        if let preset, let normalized {
            if _activePresetName != preset.name
                || _preampDb != preset.preampDb
                || _graphicGainsDb != normalized
                || _parametricBands != preset.parametricBands {
                _activePresetName = preset.name
                _preampDb = preset.preampDb
                _graphicGainsDb = normalized
                _parametricBands = preset.parametricBands
                _preampGraphicVersion &+= 1
                _parametricVersion &+= 1
                changed = true
            }
        }
        if _isEnabled != enabled {
            _isEnabled = enabled
            changed = true
        }
        guard changed else {
            os_unfair_lock_unlock(&configLock)
            return
        }
        rebuildAndPublishLocked()
        let cb = _onConfigurationChanged
        os_unfair_lock_unlock(&configLock)
        cb?()
    }

    public func updateConfiguration(
        enabled: Bool,
        sampleRate: Double? = nil,
        preampDb: Double,
        graphicGainsDb: [Double],
        parametricBands: [EQBand],
        headphoneProfile: HeadphoneProfile?
    ) {
        if let profile = headphoneProfile {
            HeadphoneProfile.registerCustom(profile)
        }
        os_unfair_lock_lock(&configLock)
        _isEnabled = enabled
        if let sr = sampleRate {
            _sampleRate = max(8000.0, sr)
        }
        _preampDb = preampDb
        var normalized = Array(repeating: 0.0, count: 10)
        for i in 0..<min(10, graphicGainsDb.count) {
            normalized[i] = graphicGainsDb[i]
        }
        _graphicGainsDb = normalized
        _parametricBands = parametricBands
        _headphoneProfile = headphoneProfile
        _preampGraphicVersion &+= 1
        _parametricVersion &+= 1
        rebuildAndPublishLocked()
        let cb = _onConfigurationChanged
        os_unfair_lock_unlock(&configLock)
        cb?()
    }

    /// Requests filter delay-line reset on the next audio render block (or immediately if offline).
    public func reset() {
        os_unfair_lock_lock(&stagingLock)
        pendingReset = true
        os_unfair_lock_unlock(&stagingLock)
    }

    /// Immediately syncs staged coefficients and resets filter states (safe when audio thread is stopped or in unit tests).
    public func resetImmediate() {
        os_unfair_lock_lock(&stagingLock)
        let newCount = staged.bandCount
        audioSampleRate = staged.sampleRate
        for i in 0..<newCount {
            audioFilters[i].coefficients = staged.bands[i].coefficients
            audioFilterTypes[i] = staged.bands[i].filterType
            audioFilters[i].reset()
        }
        for i in newCount..<audioFilters.count {
            audioFilters[i].coefficients = .identity
            audioFilters[i].reset()
        }
        audioBandCount = newCount
        audioEnabled = staged.isEnabled
        audioVersion = staged.version
        pendingReset = false
        currentPreampLinear = staged.isEnabled || staged.isEffectivelyActive ? staged.preampLinear : 1.0
        targetPreampLinear = currentPreampLinear
        preampRampFramesLeft = 0
        changeMix = 1.0
        bypassMix = staged.isEnabled ? 1.0 : 0.0
        targetBypassMix = bypassMix
        os_unfair_lock_unlock(&stagingLock)
    }

    /// Computes combined magnitude response in dB across preamp, graphic EQ, parametric bands, and headphone profile.
    public func combinedMagnitudeResponseDb(atFrequencyHz freq: Double) -> Double {
        combinedMagnitudeResponseDb(atFrequenciesHz: [freq])[0]
    }

    /// The whole curve at once: every filter is designed one time, not again for each point.
    public func combinedMagnitudeResponseDb(atFrequenciesHz frequencies: [Double]) -> [Double] {
        os_unfair_lock_lock(&configLock)
        let sr = _sampleRate
        let enabled = _isEnabled
        let preamp = _preampDb
        let graphic = _graphicGainsDb
        let parametric = _parametricBands
        let profile = _headphoneProfile
        os_unfair_lock_unlock(&configLock)

        var baseDb = 0.0
        var filters: [BiquadCoefficients] = []

        if enabled {
            baseDb += preamp
            for i in 0..<min(10, graphic.count) where abs(graphic[i]) > 1e-4 {
                filters.append(BiquadCoefficients.design(
                    type: .peaking,
                    frequencyHz: EQPreset.graphicFrequenciesHz[i],
                    sampleRate: sr,
                    gainDb: graphic[i],
                    q: Self.graphicBandQ
                ))
            }
        }
        if let profile { baseDb += profile.preampDb }
        for band in (enabled ? parametric : []) + (profile?.bands ?? []) where band.isEnabled {
            filters.append(BiquadCoefficients.design(
                type: band.filterType,
                frequencyHz: band.frequencyHz,
                sampleRate: sr,
                gainDb: band.gainDb,
                q: band.q
            ))
        }

        return frequencies.map { freq in
            filters.reduce(baseDb) { $0 + $1.magnitudeResponseDb(atFrequencyHz: freq, sampleRate: sr) }
        }
    }

    /// Generates logarithmically spaced plot frequencies from `minHz` to `maxHz` (20 Hz–20 kHz default).
    public static func logarithmicPlotFrequencies(
        count: Int = 96,
        minHz: Double = 20.0,
        maxHz: Double = 20_000.0
    ) -> [Double] {
        let clampedCount = max(2, count)
        let lo = log10(max(1.0, minHz))
        let hi = log10(max(minHz + 1.0, maxHz))
        let step = (hi - lo) / Double(clampedCount - 1)
        return (0..<clampedCount).map { idx in
            pow(10.0, lo + Double(idx) * step)
        }
    }

    /// Evaluates the exact biquad frequency response curve (in dB) for an `EQSettings` snapshot
    /// across `frequenciesHz`. Pre-computes biquad coefficients once so 120 Hz interactive dragging
    /// stays well under 0.1 ms per frame.
    public static func frequencyResponseCurve(
        settings: EQSettings,
        frequenciesHz: [Double],
        sampleRate: Double = 48_000.0,
        includePreamp: Bool = true,
        includeHeadphoneProfile: Bool = true
    ) -> [Double] {
        guard !frequenciesHz.isEmpty else { return [] }
        let sr = max(8_000.0, sampleRate)
        var coeffsList: [BiquadCoefficients] = []
        coeffsList.reserveCapacity(24)
        var baseDb = 0.0

        if settings.isEnabled {
            if includePreamp {
                baseDb += settings.preampDb
            }
            for i in 0..<min(10, settings.graphicGainsDb.count) {
                let gain = settings.graphicGainsDb[i]
                if abs(gain) > 1e-4 {
                    coeffsList.append(BiquadCoefficients.design(
                        type: .peaking,
                        frequencyHz: EQPreset.graphicFrequenciesHz[i],
                        sampleRate: sr,
                        gainDb: gain,
                        q: Self.graphicBandQ
                    ))
                }
            }
            for band in settings.parametricBands where band.isEnabled {
                coeffsList.append(BiquadCoefficients.design(
                    type: band.filterType,
                    frequencyHz: band.frequencyHz,
                    sampleRate: sr,
                    gainDb: band.gainDb,
                    q: band.q
                ))
            }
        }

        if includeHeadphoneProfile,
           let profileID = settings.headphoneProfileID,
           let profile = HeadphoneProfile.resolve(id: profileID) {
            if includePreamp {
                baseDb += profile.preampDb
            }
            for band in profile.bands where band.isEnabled {
                coeffsList.append(BiquadCoefficients.design(
                    type: band.filterType,
                    frequencyHz: band.frequencyHz,
                    sampleRate: sr,
                    gainDb: band.gainDb,
                    q: band.q
                ))
            }
        }

        return frequenciesHz.map { freq in
            var sum = baseDb
            for coeffs in coeffsList {
                sum += coeffs.magnitudeResponseDb(atFrequencyHz: freq, sampleRate: sr)
            }
            return sum
        }
    }

    /// The highest point of the whole curve between 20 Hz and 20 kHz (0 if it only cuts), and the preamp, in steps of
    /// 0.5 dB down to -18 dB, that keeps the equalizer without the headphone correction at or below 0 dB.
    public static func peakBoostAndRecommendedPreamp(
        for settings: EQSettings,
        sampleRate: Double = 48_000.0
    ) -> (peakPositiveDb: Double, recommendedPreampDb: Double) {
        // A narrow filter fits between two points of an even grid: +9 dB with Q 16 was read as +4.7 dB. So each filter
        // is also read at its own frequency and close to it.
        let profile = settings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }
        let rate = max(8_000, sampleRate)
        let highest = min(20_000, rate * 0.495)
        let graphic = zip(EQPreset.graphicFrequenciesHz, settings.graphicGainsDb).map {
            EQBand(frequencyHz: $0, gainDb: abs($1) > 1e-4 ? $1 : 0, q: graphicBandQ)
        }
        let own = settings.isEnabled ? graphic + settings.parametricBands.filter(\.isEnabled) : []
        let correction = (profile?.bands ?? []).filter(\.isEnabled)

        func highestPoint(of bands: [EQBand]) -> Double {
            let filters = bands.map {
                BiquadCoefficients.design(type: $0.filterType, frequencyHz: $0.frequencyHz, sampleRate: rate, gainDb: $0.gainDb, q: $0.q)
            }.filter { !$0.isIdentity }
            func level(_ hz: Double) -> Double {
                filters.reduce(0) { $0 + $1.magnitudeResponseDb(atFrequencyHz: hz, sampleRate: rate) }
            }
            let around = bands.flatMap { band -> [Double] in
                let centre = min(max(band.frequencyHz, 1), rate * 0.495)
                var peaks = [centre]
                if band.filterType == .lowShelf || band.filterType == .highShelf {
                    // The hump of a steep shelf lies beside its frequency.
                    peaks += [band.gainDb, -band.gainDb].map {
                        atan(tan(Double.pi * centre / rate) * pow(10, $0 / 80)) * rate / Double.pi
                    }
                }
                return peaks.flatMap { peak in [-0.5, -0.25, 0, 0.25, 0.5].map { peak * pow(2, $0 / max(0.7, band.q)) } }
            }
            let grid = (logarithmicPlotFrequencies(count: 80, maxHz: highest) + around.filter { (20...highest).contains($0) }).sorted()
            let levels = grid.map(level)
            var best = levels.max() ?? 0
            // Between the points around each of the highest humps, where neighbouring filters push the top aside.
            let humps = levels.indices.filter { i in
                (i == 0 || levels[i] >= levels[i - 1]) && (i == levels.count - 1 || levels[i] >= levels[i + 1])
            }
            for hump in humps.sorted(by: { levels[$0] > levels[$1] }).prefix(4) {
                var low = grid[max(0, hump - 1)], high = grid[min(grid.count - 1, hump + 1)]
                for _ in 0..<3 where high > low {
                    let points = (0...8).map { low + Double($0) * (high - low) / 8 }
                    let read = points.map(level)
                    let top = read.indices.max { read[$0] < read[$1] } ?? 0
                    best = max(best, read[top])
                    (low, high) = (points[max(0, top - 1)], points[min(8, top + 1)])
                }
            }
            return best
        }
        let preamps = (settings.isEnabled ? settings.preampDb : 0) + (profile?.preampDb ?? 0)
        let peakWithCurrentPreamp = max(0.0, highestPoint(of: own + correction) + preamps)
        let maxUserBoost = max(0.0, highestPoint(of: own))
        // A hundredth of a decibel over a step is what is left of the reading, not a reason for the next step.
        let safePreamp = max(-18.0, min(0.0, -((maxUserBoost - 0.01) * 2.0).rounded(.up) / 2.0))
        return (peakWithCurrentPreamp, safePreamp)
    }

    /// The preamp that keeps a set of bands from clipping. Zero when they only cut.
    public static func safePreampDb(forBands bands: [EQBand]) -> Double {
        var settings = EQSettings()
        settings.isEnabled = true
        settings.parametricBands = bands
        return peakBoostAndRecommendedPreamp(for: settings).recommendedPreampDb
    }

    // MARK: - Comparing at equal loudness

    /// How much louder or quieter the settings make sound with the spectrum of average music (BS.1770 weighting).
    /// The untouched sound is turned down by this much in a comparison, but never up, because that could clip.
    static func comparisonLevelDb(
        isEnabled: Bool,
        preampDb: Double,
        graphicGainsDb: [Double],
        parametricBands: [EQBand],
        headphoneProfile: HeadphoneProfile?,
        sampleRate: Double
    ) -> Double {
        var filters: [BiquadCoefficients] = []
        var levelDb = headphoneProfile?.preampDb ?? 0
        var bands = headphoneProfile?.bands ?? []
        if isEnabled {
            levelDb += preampDb
            bands += parametricBands
            bands += zip(EQPreset.graphicFrequenciesHz, graphicGainsDb).map {
                EQBand(frequencyHz: $0, gainDb: $1, q: graphicBandQ, filterType: .peaking)
            }
        }
        for band in bands where band.isEnabled {
            let filter = BiquadCoefficients.design(
                type: band.filterType, frequencyHz: band.frequencyHz, sampleRate: sampleRate, gainDb: band.gainDb, q: band.q
            )
            if !filter.isIdentity { filters.append(filter) }
        }
        let weighting = BroadcastLoudnessDetector.kWeightingCoefficients(sampleRate: 48_000)
        let stages = [weighting.stage1, weighting.stage2].map {
            BiquadCoefficients(b0: $0.b0, b1: $0.b1, b2: $0.b2, a1: $0.a1, a2: $0.a2)
        }
        var before = 0.0
        var after = 0.0
        for step in 0...60 {
            // Sixths of an octave from 25 Hz. In octaves, average music is loudest around 60 to 200 Hz, falls by about 3 dB
            // per octave above that, faster from 5 kHz on, and by 6 dB per octave towards the lowest bass.
            let frequency = 25 * pow(2, Double(step) / 6)
            guard frequency < min(20_000, sampleRate * 0.45) else { break }
            var weightDb = -3 * max(0, log2(frequency / 200)) - 3 * max(0, log2(frequency / 5000)) - 6 * max(0, log2(60 / frequency))
            for stage in stages { weightDb += stage.magnitudeResponseDb(atFrequencyHz: frequency, sampleRate: 48_000) }
            let changeDb = filters.reduce(0) { $0 + $1.magnitudeResponseDb(atFrequencyHz: frequency, sampleRate: sampleRate) }
            before += pow(10, weightDb / 10)
            after += pow(10, (weightDb + changeDb) / 10)
        }
        return levelDb + 10 * log10(max(1e-12, after / before))
    }

    private func comparisonLevelDbLocked() -> Double {
        Self.comparisonLevelDb(
            isEnabled: _isEnabled, preampDb: _preampDb, graphicGainsDb: _graphicGainsDb,
            parametricBands: _parametricBands, headphoneProfile: _headphoneProfile, sampleRate: _sampleRate
        )
    }

    /// How much louder the equalizer and headphone correction make average music. A comparison cannot make up for it.
    public var loudnessGainDb: Double {
        os_unfair_lock_lock(&configLock)
        defer { os_unfair_lock_unlock(&configLock) }
        return max(0, comparisonLevelDbLocked())
    }

    /// The same for stored settings.
    public static func loudnessGainDb(of settings: EQSettings, sampleRate: Double) -> Double {
        max(0, comparisonLevelDb(for: settings, sampleRate: sampleRate))
    }

    private static func comparisonLevelDb(for settings: EQSettings, sampleRate: Double) -> Double {
        comparisonLevelDb(
            isEnabled: settings.isEnabled, preampDb: settings.preampDb, graphicGainsDb: settings.graphicGainsDb,
            parametricBands: settings.parametricBands,
            headphoneProfile: settings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }, sampleRate: sampleRate
        )
    }

    /// Settings that play without equalizer and headphone correction, as loud as `settings` does.
    public static func comparisonSettings(for settings: EQSettings, sampleRate: Double) -> EQSettings {
        var flat = EQSettings.flat
        let level = comparisonLevelDb(for: settings, sampleRate: sampleRate)
        if level < -0.05 {
            flat.isEnabled = true
            flat.preampDb = level
        }
        return flat
    }

    // MARK: - Coefficient Publishing (Non-Audio Thread)

    private func rebuildAndPublishLocked() {
        var newBands: [StagedBand] = []
        newBands.reserveCapacity(32)

        var combinedPreampDb = 0.0
        var hasActiveProcessing = false

        // Always keep stable slots 0..<10 for the 10 graphic bands (identity at 0 dB or when disabled/protected-bypassed)
        // so crossing 0 dB on any band never shifts neighboring biquad delay lines.
        let effectivelyEnabled = _isEnabled && !_isProtectedBypassed && !_isComparing
        for i in 0..<Self.graphicBandCount {
            let gain = (effectivelyEnabled && i < _graphicGainsDb.count) ? _graphicGainsDb[i] : 0.0
            if effectivelyEnabled && abs(gain) > 1e-4 {
                let coeffs = BiquadCoefficients.design(
                    type: .peaking,
                    frequencyHz: EQPreset.graphicFrequenciesHz[i],
                    sampleRate: _sampleRate,
                    gainDb: gain,
                    q: Self.graphicBandQ
                )
                newBands.append(StagedBand(coefficients: coeffs, filterType: .peaking))
                if !coeffs.isIdentity {
                    hasActiveProcessing = true
                }
            } else {
                newBands.append(StagedBand(coefficients: .identity, filterType: .peaking))
            }
        }

        if effectivelyEnabled {
            combinedPreampDb += _preampDb
            if abs(_preampDb) > 1e-4 {
                hasActiveProcessing = true
            }

            // Keep parametric band slots stable (identity when disabled)
            for band in _parametricBands where newBands.count < Self.maxActiveBands {
                if band.isEnabled {
                    let coeffs = BiquadCoefficients.design(
                        type: band.filterType,
                        frequencyHz: band.frequencyHz,
                        sampleRate: _sampleRate,
                        gainDb: band.gainDb,
                        q: band.q
                    )
                    newBands.append(StagedBand(coefficients: coeffs, filterType: band.filterType))
                    if !coeffs.isIdentity {
                        hasActiveProcessing = true
                    }
                } else {
                    newBands.append(StagedBand(coefficients: .identity, filterType: band.filterType))
                }
            }
        }

        var isEqualizerActive = hasActiveProcessing
        var isHeadphoneCorrectionActive = false
        if !_isProtectedBypassed, !_isComparing, let profile = _headphoneProfile {
            combinedPreampDb += profile.preampDb
            if abs(profile.preampDb) > 1e-4 {
                isHeadphoneCorrectionActive = true
            }
            for band in profile.bands where newBands.count < Self.maxActiveBands {
                if band.isEnabled {
                    let coeffs = BiquadCoefficients.design(
                        type: band.filterType,
                        frequencyHz: band.frequencyHz,
                        sampleRate: _sampleRate,
                        gainDb: band.gainDb,
                        q: band.q
                    )
                    newBands.append(StagedBand(coefficients: coeffs, filterType: band.filterType))
                    if !coeffs.isIdentity {
                        isHeadphoneCorrectionActive = true
                    }
                } else {
                    newBands.append(StagedBand(coefficients: .identity, filterType: band.filterType))
                }
            }
        }

        if _isComparing, !_isProtectedBypassed {
            combinedPreampDb = min(0, comparisonLevelDbLocked())
            isEqualizerActive = combinedPreampDb < -1e-4 // the level is still changed
        }

        hasActiveProcessing = isEqualizerActive || isHeadphoneCorrectionActive

        let linearPreamp = Float(pow(10.0, combinedPreampDb / 20.0))
        _configVersion &+= 1
        let nextVersion = _configVersion

        os_unfair_lock_lock(&stagingLock)
        staged.isEnabled = hasActiveProcessing
        staged.isProtected = _isProtectedBypassed
        staged.isEffectivelyActive = hasActiveProcessing
        staged.isEqualizerActive = isEqualizerActive
        staged.isHeadphoneCorrectionActive = isHeadphoneCorrectionActive
        staged.sampleRate = _sampleRate
        staged.preampLinear = hasActiveProcessing ? linearPreamp : 1.0
        staged.bandCount = newBands.count
        for i in 0..<newBands.count {
            staged.bands[i] = newBands[i]
        }
        staged.version = nextVersion
        os_unfair_lock_unlock(&stagingLock)
    }

    // MARK: - Real-Time Audio Thread Processing (Zero Allocations, Non-Blocking)

    @inline(__always)
    private func syncFromStagingNonBlocking() {
        guard os_unfair_lock_trylock(&stagingLock) else { return }
        defer { os_unfair_lock_unlock(&stagingLock) }

        if pendingReset {
            for i in 0..<audioBandCount {
                audioFilters[i].reset()
            }
            pendingReset = false
            changeMix = 1.0
        }

        if staged.version != audioVersion, staged.isProtected {
            // Protected output must be untouched from the very next buffer, so nothing fades out into it.
            audioEnabled = false
            bypassMix = 0.0
            targetBypassMix = 0.0
            changeMix = 1.0
            currentPreampLinear = 1.0
            targetPreampLinear = 1.0
            preampRampFramesLeft = 0
            audioVersion = staged.version
            return
        }

        // A change that arrives while the last large one still fades in waits for its end, at most 15 ms.
        if staged.version != audioVersion, changeMix >= 1.0 {
            let previousCount = audioBandCount
            let newCount = staged.bandCount
            let wasEnabled = audioEnabled
            let nowEnabled = staged.isEnabled
            audioSampleRate = max(8000.0, staged.sampleRate)
            let coeffRampFrames = max(1, Int((Self.coefficientSmoothingSeconds * audioSampleRate).rounded()))

            if !nowEnabled {
                // Keep active filters and preamp intact while dry/wet crossfade ramps smoothly to 0.0 over 15 ms, also when
                // something else is changed meanwhile.
                audioEnabled = false
                targetBypassMix = 0.0
                audioVersion = staged.version
                return
            }

            if !wasEnabled && bypassMix <= 1e-6 {
                // Starting cleanly from full bypass -> snap target coefficients with clean state and crossfade wet in over 15 ms
                for i in 0..<newCount {
                    let stagedBand = staged.bands[i]
                    audioFilters[i].coefficients = stagedBand.coefficients
                    audioFilterTypes[i] = stagedBand.filterType
                    audioFilters[i].reset()
                }
                if newCount < previousCount {
                    for i in newCount..<previousCount {
                        audioFilters[i].coefficients = .identity
                        audioFilters[i].reset()
                    }
                }
                currentPreampLinear = staged.preampLinear
                targetPreampLinear = staged.preampLinear
                preampRampFramesLeft = 0
                audioBandCount = newCount
                audioEnabled = true
                targetBypassMix = 1.0
                audioVersion = staged.version
                return
            }

            // Live update while active (or re-enabling mid-fade): small changes move the coefficients sample by sample,
            // large ones fade from the old filters to the new ones.
            let isLargeChange = needsFade(previousCount: previousCount)
            if isLargeChange {
                for i in 0..<previousCount { leavingFilters[i] = audioFilters[i] }
                leavingBandCount = previousCount
                leavingPreampLinear = currentPreampLinear
                changeMix = 0.0
            }
            for i in 0..<newCount {
                let stagedBand = staged.bands[i]
                let isNewSlot = (i >= previousCount)
                let typeChanged = !isNewSlot && (audioFilterTypes[i] != stagedBand.filterType)
                audioFilterTypes[i] = stagedBand.filterType
                // A filter must not start with the memory of a very different one: that gave a loud, low thump.
                if isNewSlot || typeChanged || isLargeChange {
                    audioFilters[i].coefficients = stagedBand.coefficients
                    audioFilters[i].reset()
                } else {
                    audioFilters[i].setTargetCoefficients(stagedBand.coefficients, rampFrames: coeffRampFrames)
                }
            }
            if newCount < previousCount {
                for i in newCount..<previousCount {
                    audioFilters[i].coefficients = .identity
                    audioFilters[i].reset()
                }
            }

            audioBandCount = newCount
            audioEnabled = true
            targetBypassMix = 1.0
            targetPreampLinear = staged.preampLinear
            if isLargeChange {
                currentPreampLinear = targetPreampLinear
                preampRampFramesLeft = 0
            } else if abs(targetPreampLinear - currentPreampLinear) > 1e-5 {
                preampRampStart = currentPreampLinear
                preampRampFrames = coeffRampFrames
                preampRampFramesLeft = coeffRampFrames
            }
            audioVersion = staged.version
        }
    }

    /// Whether the staged bands are too far from the ones in use to move there within 10 ms. Audio thread, staging lock held.
    @inline(__always)
    private func needsFade(previousCount: Int) -> Bool {
        let largestStep = Self.largestCoefficientStep * min(1, 48_000 / audioSampleRate)
        for i in 0..<max(previousCount, staged.bandCount) {
            let old = i < previousCount ? audioFilters[i].activeCoefficients : .identity
            let new = i < staged.bandCount ? staged.bands[i].coefficients : .identity
            if old == new { continue }
            if i >= previousCount || i >= staged.bandCount || audioFilterTypes[i] != staged.bands[i].filterType {
                return true
            }
            let distance = max(abs(old.b0 - new.b0), abs(old.b1 - new.b1), abs(old.b2 - new.b2), abs(old.a1 - new.a1), abs(old.a2 - new.a2))
            if distance > largestStep { return true }
        }
        return false
    }

    /// Next preamp value while it moves. The move takes 10 ms however short the blocks are.
    @inline(__always)
    private func advancePreamp() -> Float {
        preampRampFramesLeft -= 1
        let share = roundedFade(1 - Float(preampRampFramesLeft) / Float(preampRampFrames))
        currentPreampLinear = preampRampStart + (targetPreampLinear - preampRampStart) * share
        if preampRampFramesLeft == 0 { currentPreampLinear = targetPreampLinear }
        return currentPreampLinear
    }

    /// Processes 2 independent steady-state stereo biquads in cascade over an L1-hot `SIMD2<Double>` tile
    /// using a 2-stage software pipeline so both bands execute in parallel across FP/SIMD pipelines.
    @inline(never)
    private static func process2BandsPipelined(
        _ f0: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f1: UnsafeMutablePointer<StereoBiquadFilter>,
        tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        let c0 = f0.pointee.currentCoefficients
        let c1 = f1.pointee.currentCoefficients
        let b0_0 = SIMD2<Double>(repeating: c0.b0)
        let b1_0 = SIMD2<Double>(repeating: c0.b1)
        let b2_0 = SIMD2<Double>(repeating: c0.b2)
        let a1_0 = SIMD2<Double>(repeating: c0.a1)
        let a2_0 = SIMD2<Double>(repeating: c0.a2)

        let b0_1 = SIMD2<Double>(repeating: c1.b0)
        let b1_1 = SIMD2<Double>(repeating: c1.b1)
        let b2_1 = SIMD2<Double>(repeating: c1.b2)
        let a1_1 = SIMD2<Double>(repeating: c1.a1)
        let a2_1 = SIMD2<Double>(repeating: c1.a2)

        var z1_0 = f0.pointee.z1
        var z2_0 = f0.pointee.z2
        var z1_1 = f1.pointee.z1
        var z2_1 = f1.pointee.z2

        // Prologue: sample 0 -> band 0
        let x0Init = tile[0]
        var p0 = b0_0 * x0Init + z1_0
        z1_0 = (b1_0 * x0Init + z2_0) - a1_0 * p0
        z2_0 = b2_0 * x0Init - a2_0 * p0

        // Main loop: band 0(i) and band 1(i-1) are data-independent
        var i = 1
        while i < count {
            let x0 = tile[i]
            let x1 = p0

            let y0 = b0_0 * x0 + z1_0
            let y1 = b0_1 * x1 + z1_1

            let t0 = b1_0 * x0 + z2_0
            let t1 = b1_1 * x1 + z2_1

            z1_0 = t0 - a1_0 * y0
            z1_1 = t1 - a1_1 * y1

            z2_0 = b2_0 * x0 - a2_0 * y0
            z2_1 = b2_1 * x1 - a2_1 * y1

            tile[i &- 1] = y1
            p0 = y0
            i &+= 1
        }

        // Epilogue: flush sample count-1 through band 1
        let y1Last = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * y1Last
        z2_1 = b2_1 * p0 - a2_1 * y1Last
        tile[count &- 1] = y1Last

        f0.pointee.z1 = settledFilterState(z1_0)
        f0.pointee.z2 = settledFilterState(z2_0)
        f1.pointee.z1 = settledFilterState(z1_1)
        f1.pointee.z2 = settledFilterState(z2_1)
    }

    /// Processes 3 independent steady-state stereo biquads in cascade over an L1-hot `SIMD2<Double>` tile
    /// using a 3-stage software pipeline.
    @inline(never)
    private static func process3BandsPipelined(
        _ f0: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f1: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f2: UnsafeMutablePointer<StereoBiquadFilter>,
        tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        let c0 = f0.pointee.currentCoefficients
        let c1 = f1.pointee.currentCoefficients
        let c2 = f2.pointee.currentCoefficients

        let b0_0 = SIMD2<Double>(repeating: c0.b0)
        let b1_0 = SIMD2<Double>(repeating: c0.b1)
        let b2_0 = SIMD2<Double>(repeating: c0.b2)
        let a1_0 = SIMD2<Double>(repeating: c0.a1)
        let a2_0 = SIMD2<Double>(repeating: c0.a2)

        let b0_1 = SIMD2<Double>(repeating: c1.b0)
        let b1_1 = SIMD2<Double>(repeating: c1.b1)
        let b2_1 = SIMD2<Double>(repeating: c1.b2)
        let a1_1 = SIMD2<Double>(repeating: c1.a1)
        let a2_1 = SIMD2<Double>(repeating: c1.a2)

        let b0_2 = SIMD2<Double>(repeating: c2.b0)
        let b1_2 = SIMD2<Double>(repeating: c2.b1)
        let b2_2 = SIMD2<Double>(repeating: c2.b2)
        let a1_2 = SIMD2<Double>(repeating: c2.a1)
        let a2_2 = SIMD2<Double>(repeating: c2.a2)

        var z1_0 = f0.pointee.z1, z2_0 = f0.pointee.z2
        var z1_1 = f1.pointee.z1, z2_1 = f1.pointee.z2
        var z1_2 = f2.pointee.z1, z2_2 = f2.pointee.z2

        let s0 = tile[0]
        var p0 = b0_0 * s0 + z1_0
        z1_0 = (b1_0 * s0 + z2_0) - a1_0 * p0
        z2_0 = b2_0 * s0 - a2_0 * p0

        var p1 = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * p1
        z2_1 = b2_1 * p0 - a2_1 * p1
        let s1 = tile[1]
        p0 = b0_0 * s1 + z1_0
        z1_0 = (b1_0 * s1 + z2_0) - a1_0 * p0
        z2_0 = b2_0 * s1 - a2_0 * p0

        var i = 2
        while i < count {
            let x0 = tile[i]
            let x1 = p0
            let x2 = p1

            let y0 = b0_0 * x0 + z1_0
            let y1 = b0_1 * x1 + z1_1
            let y2 = b0_2 * x2 + z1_2

            let t0 = b1_0 * x0 + z2_0
            let t1 = b1_1 * x1 + z2_1
            let t2 = b1_2 * x2 + z2_2

            z1_0 = t0 - a1_0 * y0
            z1_1 = t1 - a1_1 * y1
            z1_2 = t2 - a1_2 * y2

            z2_0 = b2_0 * x0 - a2_0 * y0
            z2_1 = b2_1 * x1 - a2_1 * y1
            z2_2 = b2_2 * x2 - a2_2 * y2

            tile[i &- 2] = y2
            p0 = y0
            p1 = y1
            i &+= 1
        }

        let y2a = b0_2 * p1 + z1_2
        z1_2 = (b1_2 * p1 + z2_2) - a1_2 * y2a
        z2_2 = b2_2 * p1 - a2_2 * y2a
        tile[count &- 2] = y2a

        p1 = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * p1
        z2_1 = b2_1 * p0 - a2_1 * p1

        let y2b = b0_2 * p1 + z1_2
        z1_2 = (b1_2 * p1 + z2_2) - a1_2 * y2b
        z2_2 = b2_2 * p1 - a2_2 * y2b
        tile[count &- 1] = y2b

        f0.pointee.z1 = settledFilterState(z1_0)
        f0.pointee.z2 = settledFilterState(z2_0)
        f1.pointee.z1 = settledFilterState(z1_1)
        f1.pointee.z2 = settledFilterState(z2_1)
        f2.pointee.z1 = settledFilterState(z1_2)
        f2.pointee.z2 = settledFilterState(z2_2)
    }

    /// Processes 4 independent steady-state stereo biquads in cascade over an L1-hot `SIMD2<Double>` tile
    /// using a 4-stage software pipeline to hide DF-II Transposed recurrence latency across all 4 bands.
    @inline(never)
    private static func process4BandsPipelined(
        _ f0: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f1: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f2: UnsafeMutablePointer<StereoBiquadFilter>,
        _ f3: UnsafeMutablePointer<StereoBiquadFilter>,
        tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        let c0 = f0.pointee.currentCoefficients
        let c1 = f1.pointee.currentCoefficients
        let c2 = f2.pointee.currentCoefficients
        let c3 = f3.pointee.currentCoefficients

        let b0_0 = SIMD2<Double>(repeating: c0.b0)
        let b1_0 = SIMD2<Double>(repeating: c0.b1)
        let b2_0 = SIMD2<Double>(repeating: c0.b2)
        let a1_0 = SIMD2<Double>(repeating: c0.a1)
        let a2_0 = SIMD2<Double>(repeating: c0.a2)

        let b0_1 = SIMD2<Double>(repeating: c1.b0)
        let b1_1 = SIMD2<Double>(repeating: c1.b1)
        let b2_1 = SIMD2<Double>(repeating: c1.b2)
        let a1_1 = SIMD2<Double>(repeating: c1.a1)
        let a2_1 = SIMD2<Double>(repeating: c1.a2)

        let b0_2 = SIMD2<Double>(repeating: c2.b0)
        let b1_2 = SIMD2<Double>(repeating: c2.b1)
        let b2_2 = SIMD2<Double>(repeating: c2.b2)
        let a1_2 = SIMD2<Double>(repeating: c2.a1)
        let a2_2 = SIMD2<Double>(repeating: c2.a2)

        let b0_3 = SIMD2<Double>(repeating: c3.b0)
        let b1_3 = SIMD2<Double>(repeating: c3.b1)
        let b2_3 = SIMD2<Double>(repeating: c3.b2)
        let a1_3 = SIMD2<Double>(repeating: c3.a1)
        let a2_3 = SIMD2<Double>(repeating: c3.a2)

        var z1_0 = f0.pointee.z1, z2_0 = f0.pointee.z2
        var z1_1 = f1.pointee.z1, z2_1 = f1.pointee.z2
        var z1_2 = f2.pointee.z1, z2_2 = f2.pointee.z2
        var z1_3 = f3.pointee.z1, z2_3 = f3.pointee.z2

        // Prologue step 0: sample 0 -> band 0
        let s0 = tile[0]
        var p0 = b0_0 * s0 + z1_0
        z1_0 = (b1_0 * s0 + z2_0) - a1_0 * p0
        z2_0 = b2_0 * s0 - a2_0 * p0

        // Prologue step 1: sample 0 -> band 1, sample 1 -> band 0
        var p1 = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * p1
        z2_1 = b2_1 * p0 - a2_1 * p1
        let s1 = tile[1]
        p0 = b0_0 * s1 + z1_0
        z1_0 = (b1_0 * s1 + z2_0) - a1_0 * p0
        z2_0 = b2_0 * s1 - a2_0 * p0

        // Prologue step 2: sample 0 -> band 2, sample 1 -> band 1, sample 2 -> band 0
        var p2 = b0_2 * p1 + z1_2
        z1_2 = (b1_2 * p1 + z2_2) - a1_2 * p2
        z2_2 = b2_2 * p1 - a2_2 * p2
        p1 = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * p1
        z2_1 = b2_1 * p0 - a2_1 * p1
        let s2 = tile[2]
        p0 = b0_0 * s2 + z1_0
        z1_0 = (b1_0 * s2 + z2_0) - a1_0 * p0
        z2_0 = b2_0 * s2 - a2_0 * p0

        // Main loop: all 4 bands are 100% data-independent per iteration
        var i = 3
        while i < count {
            let x0 = tile[i]
            let x1 = p0
            let x2 = p1
            let x3 = p2

            let y0 = b0_0 * x0 + z1_0
            let y1 = b0_1 * x1 + z1_1
            let y2 = b0_2 * x2 + z1_2
            let y3 = b0_3 * x3 + z1_3

            let t0 = b1_0 * x0 + z2_0
            let t1 = b1_1 * x1 + z2_1
            let t2 = b1_2 * x2 + z2_2
            let t3 = b1_3 * x3 + z2_3

            z1_0 = t0 - a1_0 * y0
            z1_1 = t1 - a1_1 * y1
            z1_2 = t2 - a1_2 * y2
            z1_3 = t3 - a1_3 * y3

            z2_0 = b2_0 * x0 - a2_0 * y0
            z2_1 = b2_1 * x1 - a2_1 * y1
            z2_2 = b2_2 * x2 - a2_2 * y2
            z2_3 = b2_3 * x3 - a2_3 * y3

            tile[i &- 3] = y3
            p0 = y0
            p1 = y1
            p2 = y2
            i &+= 1
        }

        // Epilogue step 0 -> tile[count - 3]
        let y3a = b0_3 * p2 + z1_3
        z1_3 = (b1_3 * p2 + z2_3) - a1_3 * y3a
        z2_3 = b2_3 * p2 - a2_3 * y3a
        tile[count &- 3] = y3a

        p2 = b0_2 * p1 + z1_2
        z1_2 = (b1_2 * p1 + z2_2) - a1_2 * p2
        z2_2 = b2_2 * p1 - a2_2 * p2

        p1 = b0_1 * p0 + z1_1
        z1_1 = (b1_1 * p0 + z2_1) - a1_1 * p1
        z2_1 = b2_1 * p0 - a2_1 * p1

        // Epilogue step 1 -> tile[count - 2]
        let y3b = b0_3 * p2 + z1_3
        z1_3 = (b1_3 * p2 + z2_3) - a1_3 * y3b
        z2_3 = b2_3 * p2 - a2_3 * y3b
        tile[count &- 2] = y3b

        p2 = b0_2 * p1 + z1_2
        z1_2 = (b1_2 * p1 + z2_2) - a1_2 * p2
        z2_2 = b2_2 * p1 - a2_2 * p2

        // Epilogue step 2 -> tile[count - 1]
        let y3c = b0_3 * p2 + z1_3
        z1_3 = (b1_3 * p2 + z2_3) - a1_3 * y3c
        z2_3 = b2_3 * p2 - a2_3 * y3c
        tile[count &- 1] = y3c

        f0.pointee.z1 = settledFilterState(z1_0)
        f0.pointee.z2 = settledFilterState(z2_0)
        f1.pointee.z1 = settledFilterState(z1_1)
        f1.pointee.z2 = settledFilterState(z2_1)
        f2.pointee.z1 = settledFilterState(z1_2)
        f2.pointee.z2 = settledFilterState(z2_2)
        f3.pointee.z1 = settledFilterState(z1_3)
        f3.pointee.z2 = settledFilterState(z2_3)
    }

    @inline(__always)
    private static func flushPendingBands(
        pending: Int,
        i0: Int,
        i1: Int,
        i2: Int,
        filters: UnsafeMutablePointer<StereoBiquadFilter>,
        tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        if pending == 0 { return }
        if pending == 1 {
            filters.advanced(by: i0).pointee.processStereoTile(tile, count: count)
        } else if pending == 2 {
            if count >= 2 {
                process2BandsPipelined(
                    filters.advanced(by: i0),
                    filters.advanced(by: i1),
                    tile: tile,
                    count: count
                )
            } else {
                filters.advanced(by: i0).pointee.processStereoTile(tile, count: count)
                filters.advanced(by: i1).pointee.processStereoTile(tile, count: count)
            }
        } else {
            if count >= 3 {
                process3BandsPipelined(
                    filters.advanced(by: i0),
                    filters.advanced(by: i1),
                    filters.advanced(by: i2),
                    tile: tile,
                    count: count
                )
            } else {
                filters.advanced(by: i0).pointee.processStereoTile(tile, count: count)
                filters.advanced(by: i1).pointee.processStereoTile(tile, count: count)
                filters.advanced(by: i2).pointee.processStereoTile(tile, count: count)
            }
        }
    }

    /// Runs a cascade of `bandCount` stereo biquads over a contiguous `SIMD2<Double>` L1 tile,
    /// skipping identity bands and batching consecutive steady-state bands into software-pipelined groups.
    @inline(never)
    private static func processBandCascadeOnTile(
        filters: UnsafeMutablePointer<StereoBiquadFilter>,
        bandCount: Int,
        tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        var i0 = 0
        var i1 = 0
        var i2 = 0
        var pending = 0

        for b in 0..<bandCount {
            let fPtr = filters.advanced(by: b)
            if fPtr.pointee.rampSamplesRemaining > 0 {
                if pending > 0 {
                    flushPendingBands(pending: pending, i0: i0, i1: i1, i2: i2, filters: filters, tile: tile, count: count)
                    pending = 0
                }
                fPtr.pointee.processStereoTile(tile, count: count)
            } else if !fPtr.pointee.isCurrentIdentity {
                if pending == 0 {
                    i0 = b
                    pending = 1
                } else if pending == 1 {
                    i1 = b
                    pending = 2
                } else if pending == 2 {
                    i2 = b
                    pending = 3
                } else {
                    if count >= 4 {
                        process4BandsPipelined(
                            filters.advanced(by: i0),
                            filters.advanced(by: i1),
                            filters.advanced(by: i2),
                            fPtr,
                            tile: tile,
                            count: count
                        )
                    } else {
                        filters.advanced(by: i0).pointee.processStereoTile(tile, count: count)
                        filters.advanced(by: i1).pointee.processStereoTile(tile, count: count)
                        filters.advanced(by: i2).pointee.processStereoTile(tile, count: count)
                        fPtr.pointee.processStereoTile(tile, count: count)
                    }
                    pending = 0
                }
            }
        }
        if pending > 0 {
            flushPendingBands(pending: pending, i0: i0, i1: i1, i2: i2, filters: filters, tile: tile, count: count)
        }
    }

    /// Mixes the old filters into a chunk that already went through the new ones.
    private func fadeFromLeavingFilters(
        dryLeft: UnsafePointer<Float>,
        dryRight: UnsafePointer<Float>,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>?,
        stride: Int,
        frameCount: Int
    ) {
        let step = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * audioSampleRate))
        let pre = leavingPreampLinear
        let bandCount = leavingBandCount
        leavingScratchL.withUnsafeMutableBufferPointer { oldL in
            leavingScratchR.withUnsafeMutableBufferPointer { oldR in
                let oldLPtr = oldL.baseAddress!
                let oldRPtr = oldR.baseAddress!
                if bandCount > 0 {
                    simdTile.withUnsafeMutableBufferPointer { tileBuf in
                        leavingFilters.withUnsafeMutableBufferPointer { filtersBuf in
                            let tilePtr = tileBuf.baseAddress!
                            let filtersPtr = filtersBuf.baseAddress!
                            var off = 0
                            var rem = frameCount
                            while rem > 0 {
                                let n = min(rem, Self.simdTileCapacity)
                                for i in 0..<n {
                                    tilePtr[i] = SIMD2<Double>(
                                        Double(dryLeft[off + i] * pre),
                                        Double(dryRight[off + i] * pre)
                                    )
                                }
                                Self.processBandCascadeOnTile(
                                    filters: filtersPtr,
                                    bandCount: bandCount,
                                    tile: tilePtr,
                                    count: n
                                )
                                for i in 0..<n {
                                    let v = tilePtr[i]
                                    oldLPtr[off + i] = Float(v.x)
                                    oldRPtr[off + i] = Float(v.y)
                                }
                                off += n
                                rem -= n
                            }
                        }
                    }
                } else {
                    for i in 0..<frameCount {
                        oldLPtr[i] = dryLeft[i] * pre
                        oldRPtr[i] = dryRight[i] * pre
                    }
                }
                for i in 0..<frameCount where changeMix < 1.0 {
                    changeMix = min(1.0, changeMix + step)
                    let share = roundedFade(changeMix)
                    let index = i * stride
                    left[index] = oldLPtr[i] + (left[index] - oldLPtr[i]) * share
                    if let right { right[index] = oldRPtr[i] + (right[index] - oldRPtr[i]) * share }
                }
            }
        }
    }

    @inline(__always)
    private func processWetStereoInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        let bandCount = audioBandCount
        guard bandCount > 0 else {
            let rampFrames = min(frameCount, preampRampFramesLeft)
            for i in 0..<rampFrames {
                let g = advancePreamp()
                left[i] *= g
                right[i] *= g
            }
            let gain = currentPreampLinear
            if rampFrames < frameCount, abs(gain - 1.0) > 1e-5 {
                for i in rampFrames..<frameCount {
                    left[i] *= gain
                    right[i] *= gain
                }
            }
            return
        }

        simdTile.withUnsafeMutableBufferPointer { tileBuf in
            audioFilters.withUnsafeMutableBufferPointer { filtersBuf in
                let tilePtr = tileBuf.baseAddress!
                let filtersPtr = filtersBuf.baseAddress!
                var offset = 0
                var remaining = frameCount
                while remaining > 0 {
                    let n = min(remaining, Self.simdTileCapacity)
                    let lPtr = left.advanced(by: offset)
                    let rPtr = right.advanced(by: offset)

                    let rampFrames = min(n, preampRampFramesLeft)
                    for i in 0..<rampFrames {
                        let g = advancePreamp()
                        tilePtr[i] = SIMD2<Double>(Double(lPtr[i] * g), Double(rPtr[i] * g))
                    }
                    let gain = currentPreampLinear
                    if rampFrames < n {
                        if abs(gain - 1.0) > 1e-5 {
                            let vGain = SIMD2<Double>(repeating: Double(gain))
                            for i in rampFrames..<n {
                                tilePtr[i] = SIMD2<Double>(Double(lPtr[i]), Double(rPtr[i])) * vGain
                            }
                        } else {
                            for i in rampFrames..<n {
                                tilePtr[i] = SIMD2<Double>(Double(lPtr[i]), Double(rPtr[i]))
                            }
                        }
                    }

                    Self.processBandCascadeOnTile(
                        filters: filtersPtr,
                        bandCount: bandCount,
                        tile: tilePtr,
                        count: n
                    )

                    for i in 0..<n {
                        let v = tilePtr[i]
                        lPtr[i] = Float(v.x)
                        rPtr[i] = Float(v.y)
                    }

                    offset += n
                    remaining -= n
                }
            }
        }
    }

    /// Processes de-interleaved stereo buffers in-place on the real-time audio thread.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        syncFromStagingNonBlocking()

        if !audioEnabled && bypassMix <= 1e-6 && targetBypassMix <= 1e-6 {
            return
        }

        // Steady-state full wet path (zero scratch copy overhead)
        if audioEnabled && bypassMix >= 1.0 - 1e-6 && targetBypassMix >= 1.0 - 1e-6 && changeMix >= 1.0 {
            bypassMix = 1.0
            processWetStereoInPlace(left: left, right: right, frameCount: frameCount)
            return
        }

        // Click-free 15 ms dry/wet bypass crossfade using pre-allocated scratch buffers
        let fadeStep = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * audioSampleRate))
        var offset = 0
        var remaining = frameCount

        while remaining > 0 {
            let chunk = min(remaining, Self.dryScratchCapacity)
            let lPtr = left.advanced(by: offset)
            let rPtr = right.advanced(by: offset)

            dryScratchL.withUnsafeMutableBufferPointer { dL in
                dryScratchR.withUnsafeMutableBufferPointer { dR in
                    dL.baseAddress!.update(from: lPtr, count: chunk)
                    dR.baseAddress!.update(from: rPtr, count: chunk)

                    processWetStereoInPlace(left: lPtr, right: rPtr, frameCount: chunk)
                    if changeMix < 1.0 {
                        fadeFromLeavingFilters(
                            dryLeft: dL.baseAddress!, dryRight: dR.baseAddress!,
                            left: lPtr, right: rPtr, stride: 1, frameCount: chunk
                        )
                    }

                    var mix = bypassMix
                    let target = targetBypassMix
                    for i in 0..<chunk {
                        if mix < target {
                            mix = min(target, mix + fadeStep)
                        } else if mix > target {
                            mix = max(target, mix - fadeStep)
                        }
                        let share = roundedFade(mix)
                        let dryGain = 1.0 - share
                        lPtr[i] = dL[i] * dryGain + lPtr[i] * share
                        rPtr[i] = dR[i] * dryGain + rPtr[i] * share
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !audioEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            currentPreampLinear = 1.0
            targetPreampLinear = 1.0
            for b in 0..<audioBandCount {
                audioFilters[b].reset()
            }
        }
    }

    @inline(__always)
    private func processWetInterleavedInPlace(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int
    ) {
        let bandCount = audioBandCount
        if channels == 1 || bandCount == 0 {
            let rampFrames = min(frameCount, preampRampFramesLeft)
            for i in 0..<rampFrames {
                let g = advancePreamp()
                let base = i * channels
                for c in 0..<channels {
                    buffer[base + c] *= g
                }
            }
            let gain = currentPreampLinear
            if rampFrames < frameCount, abs(gain - 1.0) > 1e-5 {
                for i in (rampFrames * channels)..<(frameCount * channels) {
                    buffer[i] *= gain
                }
            }
            if bandCount > 0 {
                audioFilters.withUnsafeMutableBufferPointer { filtersBuf in
                    let filtersPtr = filtersBuf.baseAddress!
                    for b in 0..<bandCount {
                        filtersPtr.advanced(by: b).pointee.processInterleaved(
                            samples: buffer,
                            frameCount: frameCount,
                            channels: channels
                        )
                    }
                }
            }
            return
        }

        simdTile.withUnsafeMutableBufferPointer { tileBuf in
            audioFilters.withUnsafeMutableBufferPointer { filtersBuf in
                let tilePtr = tileBuf.baseAddress!
                let filtersPtr = filtersBuf.baseAddress!
                var offset = 0
                var remaining = frameCount
                while remaining > 0 {
                    let n = min(remaining, Self.simdTileCapacity)
                    let ptr = buffer.advanced(by: offset * channels)

                    let rampFrames = min(n, preampRampFramesLeft)
                    if channels == 2 {
                        for i in 0..<rampFrames {
                            let g = advancePreamp()
                            let base = i * 2
                            tilePtr[i] = SIMD2<Double>(Double(ptr[base] * g), Double(ptr[base + 1] * g))
                        }
                        let gain = currentPreampLinear
                        if rampFrames < n {
                            if abs(gain - 1.0) > 1e-5 {
                                let vGain = SIMD2<Double>(repeating: Double(gain))
                                for i in rampFrames..<n {
                                    let base = i * 2
                                    tilePtr[i] = SIMD2<Double>(Double(ptr[base]), Double(ptr[base + 1])) * vGain
                                }
                            } else {
                                for i in rampFrames..<n {
                                    let base = i * 2
                                    tilePtr[i] = SIMD2<Double>(Double(ptr[base]), Double(ptr[base + 1]))
                                }
                            }
                        }

                        Self.processBandCascadeOnTile(
                            filters: filtersPtr,
                            bandCount: bandCount,
                            tile: tilePtr,
                            count: n
                        )

                        for i in 0..<n {
                            let v = tilePtr[i]
                            let base = i * 2
                            ptr[base] = Float(v.x)
                            ptr[base + 1] = Float(v.y)
                        }
                    } else {
                        for i in 0..<rampFrames {
                            let g = advancePreamp()
                            let base = i * channels
                            tilePtr[i] = SIMD2<Double>(Double(ptr[base] * g), Double(ptr[base + 1] * g))
                            for c in 2..<channels {
                                ptr[base + c] *= g
                            }
                        }
                        let gain = currentPreampLinear
                        if rampFrames < n {
                            if abs(gain - 1.0) > 1e-5 {
                                let vGain = SIMD2<Double>(repeating: Double(gain))
                                for i in rampFrames..<n {
                                    let base = i * channels
                                    tilePtr[i] = SIMD2<Double>(Double(ptr[base]), Double(ptr[base + 1])) * vGain
                                    for c in 2..<channels {
                                        ptr[base + c] *= gain
                                    }
                                }
                            } else {
                                for i in rampFrames..<n {
                                    let base = i * channels
                                    tilePtr[i] = SIMD2<Double>(Double(ptr[base]), Double(ptr[base + 1]))
                                }
                            }
                        }

                        Self.processBandCascadeOnTile(
                            filters: filtersPtr,
                            bandCount: bandCount,
                            tile: tilePtr,
                            count: n
                        )

                        for i in 0..<n {
                            let v = tilePtr[i]
                            let base = i * channels
                            ptr[base] = Float(v.x)
                            ptr[base + 1] = Float(v.y)
                        }
                    }

                    offset += n
                    remaining -= n
                }
            }
        }
    }

    /// Processes interleaved PCM samples in-place on the real-time audio thread.
    public func processInterleaved(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int = 2
    ) {
        guard frameCount > 0, channels >= 1 else { return }
        syncFromStagingNonBlocking()

        if !audioEnabled && bypassMix <= 1e-6 && targetBypassMix <= 1e-6 {
            return
        }

        if audioEnabled && bypassMix >= 1.0 - 1e-6 && targetBypassMix >= 1.0 - 1e-6 && changeMix >= 1.0 {
            bypassMix = 1.0
            processWetInterleavedInPlace(buffer, frameCount: frameCount, channels: channels)
            return
        }

        let fadeStep = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * audioSampleRate))
        var offset = 0
        var remaining = frameCount

        while remaining > 0 {
            let chunk = min(remaining, Self.dryScratchCapacity)
            let ptr = buffer.advanced(by: offset * channels)

            dryScratchL.withUnsafeMutableBufferPointer { dL in
                dryScratchR.withUnsafeMutableBufferPointer { dR in
                    if channels == 1 {
                        for i in 0..<chunk { dL[i] = ptr[i] }
                    } else {
                        for i in 0..<chunk {
                            let base = i * channels
                            dL[i] = ptr[base]
                            dR[i] = ptr[base + 1]
                        }
                    }

                    processWetInterleavedInPlace(ptr, frameCount: chunk, channels: channels)
                    if changeMix < 1.0 {
                        fadeFromLeavingFilters(
                            dryLeft: dL.baseAddress!, dryRight: channels == 1 ? dL.baseAddress! : dR.baseAddress!,
                            left: ptr, right: channels == 1 ? nil : ptr.advanced(by: 1), stride: channels, frameCount: chunk
                        )
                    }

                    var mix = bypassMix
                    let target = targetBypassMix
                    if channels == 1 {
                        for i in 0..<chunk {
                            if mix < target { mix = min(target, mix + fadeStep) }
                            else if mix > target { mix = max(target, mix - fadeStep) }
                            let share = roundedFade(mix)
                            ptr[i] = dL[i] * (1.0 - share) + ptr[i] * share
                        }
                    } else {
                        for i in 0..<chunk {
                            if mix < target { mix = min(target, mix + fadeStep) }
                            else if mix > target { mix = max(target, mix - fadeStep) }
                            let share = roundedFade(mix)
                            let dryGain = 1.0 - share
                            let base = i * channels
                            ptr[base] = dL[i] * dryGain + ptr[base] * share
                            ptr[base + 1] = dR[i] * dryGain + ptr[base + 1] * share
                        }
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !audioEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            currentPreampLinear = 1.0
            targetPreampLinear = 1.0
            for b in 0..<audioBandCount {
                audioFilters[b].reset()
            }
        }
    }
}
