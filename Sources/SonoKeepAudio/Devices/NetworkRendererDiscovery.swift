import Foundation
import Network
import Darwin
import Synchronization
import SonoKeepCore

/// Network audio streaming protocol discovered on the local LAN.
public enum NetworkRendererProtocol: String, Codable, CaseIterable, Sendable, Hashable {
    case airPlay
    case raop
    case upnpDLNA
    case openHome
    case googleCast

    public var displayName: String {
        switch self {
        case .airPlay: return "AirPlay 2"
        case .raop: return "AirPlay Audio (RAOP)"
        case .upnpDLNA: return "UPnP / DLNA"
        case .openHome: return "OpenHome"
        case .googleCast: return "Google Cast"
        }
    }
}

/// Represents a discovered LAN network audio renderer (AirPlay 2, RAOP, UPnP/DLNA, OpenHome).
public struct NetworkAudioRenderer: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let rendererProtocol: NetworkRendererProtocol
    public let serviceType: String
    public let domain: String
    public let host: String?
    public let port: Int?
    public let model: String?
    public let locationURL: String?
    public let supportsLossless: Bool
    public let txtRecords: [String: String]

    public init(
        id: String,
        name: String,
        rendererProtocol: NetworkRendererProtocol,
        serviceType: String,
        domain: String = "local.",
        host: String? = nil,
        port: Int? = nil,
        model: String? = nil,
        locationURL: String? = nil,
        supportsLossless: Bool = true,
        txtRecords: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.rendererProtocol = rendererProtocol
        self.serviceType = serviceType
        self.domain = domain
        self.host = host
        self.port = port
        self.model = model
        self.locationURL = locationURL
        self.supportsLossless = supportsLossless
        self.txtRecords = txtRecords
    }
}

/// Discovers AirPlay 2 (`_airplay._tcp`, `_raop._tcp`), OpenHome (`_ohmedia._tcp`),
/// and UPnP/DLNA MediaRenderers on the local network via Bonjour (`NWBrowser`) and SSDP M-SEARCH.
public final class NetworkRendererDiscovery: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "audio.sonokeep.audio.networkdiscovery", qos: .utility)
    private let ssdpQueue = DispatchQueue(label: "audio.sonokeep.audio.networkdiscovery.ssdp", qos: .utility)

    private var browsers: [NWBrowser] = []
    private var renderersByKey: [String: NetworkAudioRenderer] = [:]
    private var isDiscovering: Bool = false
    private var ssdpWorkItem: DispatchWorkItem?
    private let ssdpCancelled = Atomic<Bool>(false)

    public var onRenderersChanged: (([NetworkAudioRenderer]) -> Void)?

    public init() {}

    deinit {
        stopDiscovery()
    }

    public var discoveredRenderers: [NetworkAudioRenderer] {
        lock.lock()
        defer { lock.unlock() }
        return deduplicatedSortedRenderersLocked()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDiscovering
    }

    /// Starts Bonjour (`NWBrowser`) discovery for AirPlay/RAOP/OpenHome and optional SSDP probing for UPnP/DLNA.
    public func startDiscovery(includeSSDP: Bool = true) {
        lock.lock()
        guard !isDiscovering else {
            lock.unlock()
            return
        }
        isDiscovering = true
        renderersByKey.removeAll()
        lock.unlock()

        let serviceDescriptors: [(String, NetworkRendererProtocol)] = [
            ("_airplay._tcp", .airPlay),
            ("_raop._tcp", .raop),
            ("_ohmedia._tcp", .openHome),
            ("_googlecast._tcp", .googleCast)
        ]

        var createdBrowsers: [NWBrowser] = []
        for (serviceType, proto) in serviceDescriptors {
            let params = NWParameters()
            params.includePeerToPeer = true
            let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: serviceType, domain: "local.")
            let browser = NWBrowser(for: descriptor, using: params)

            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.handleBonjourResults(results, serviceType: serviceType, proto: proto)
            }
            browser.stateUpdateHandler = { _ in }
            browser.start(queue: queue)
            createdBrowsers.append(browser)
        }

        lock.lock()
        browsers = createdBrowsers
        lock.unlock()

        if includeSSDP {
            ssdpCancelled.store(false, ordering: .releasing)
            let workItem = DispatchWorkItem { [weak self] in
                self?.probeSSDPUPnPRenderers()
            }
            lock.withLock {
                ssdpWorkItem = workItem
            }
            ssdpQueue.async(execute: workItem)
        }
    }

    public func stopDiscovery() {
        lock.lock()
        guard isDiscovering else {
            lock.unlock()
            return
        }
        isDiscovering = false
        let activeBrowsers = browsers
        browsers.removeAll()
        let activeSSDP = ssdpWorkItem
        ssdpWorkItem = nil
        lock.unlock()

        ssdpCancelled.store(true, ordering: .releasing)
        for browser in activeBrowsers {
            browser.cancel()
        }
        activeSSDP?.cancel()
    }

    /// Matches a discovered AirPlay renderer to a macOS CoreAudio AirPlay output device if already connected.
    public func matchingCoreAudioDevice(
        for renderer: NetworkAudioRenderer,
        in devices: [AudioDeviceInfo]
    ) -> AudioDeviceInfo? {
        guard renderer.rendererProtocol == .airPlay || renderer.rendererProtocol == .raop else {
            return nil
        }
        let targetName = renderer.name.lowercased()
        return devices.first { device in
            device.transportType == .airPlay && device.name.lowercased() == targetName
        }
    }

    // MARK: - Bonjour Processing

    private func handleBonjourResults(
        _ results: Set<NWBrowser.Result>,
        serviceType: String,
        proto: NetworkRendererProtocol
    ) {
        var discoveredForService: [String: NetworkAudioRenderer] = [:]

        for result in results {
            guard case let .service(rawName, type, domain, _) = result.endpoint else { continue }
            let cleanName = Self.cleanServiceName(rawName, protocol: proto)
            var txt: [String: String] = [:]
            if case let .bonjour(record) = result.metadata {
                for key in record.dictionary.keys {
                    if let val = record.dictionary[key] {
                        txt[key] = val
                    }
                }
            }

            let model = txt["model"] ?? txt["am"] ?? txt["md"]
            let key = "\(serviceType)|\(rawName)|\(domain)"
            let supportsLossless = (proto == .airPlay || proto == .raop || proto == .openHome || proto == .upnpDLNA)

            discoveredForService[key] = NetworkAudioRenderer(
                id: key,
                name: cleanName,
                rendererProtocol: proto,
                serviceType: type,
                domain: domain,
                host: nil,
                port: nil,
                model: model,
                locationURL: nil,
                supportsLossless: supportsLossless,
                txtRecords: txt
            )
        }

        lock.lock()
        // Replace entries belonging to this serviceType
        renderersByKey = renderersByKey.filter { !$0.key.hasPrefix("\(serviceType)|") }
        for (k, v) in discoveredForService {
            renderersByKey[k] = v
        }
        let snapshot = deduplicatedSortedRenderersLocked()
        lock.unlock()

        onRenderersChanged?(snapshot)
    }

    /// Strips the `<MAC>@` prefix from `_raop._tcp` Bonjour names (e.g. `AABBCCDDEEFF@Living Room` -> `Living Room`).
    public static func cleanServiceName(_ rawName: String, protocol proto: NetworkRendererProtocol) -> String {
        if proto == .raop, let atIndex = rawName.firstIndex(of: "@") {
            let suffix = String(rawName[rawName.index(after: atIndex)...]).trimmingCharacters(in: .whitespaces)
            if !suffix.isEmpty { return suffix }
        }
        return rawName
    }

    private func deduplicatedSortedRenderersLocked() -> [NetworkAudioRenderer] {
        // Merge _airplay._tcp and _raop._tcp entries that represent the same physical speaker,
        // preferring AirPlay 2 over legacy RAOP while preserving TXT metadata.
        var byNormalizedName: [String: NetworkAudioRenderer] = [:]
        for renderer in renderersByKey.values {
            let groupKey: String
            if renderer.rendererProtocol == .airPlay || renderer.rendererProtocol == .raop {
                groupKey = "airplay|\(renderer.name.lowercased())"
            } else {
                groupKey = "\(renderer.rendererProtocol.rawValue)|\(renderer.id)"
            }

            if let existing = byNormalizedName[groupKey] {
                if existing.rendererProtocol == .raop && renderer.rendererProtocol == .airPlay {
                    byNormalizedName[groupKey] = renderer
                }
            } else {
                byNormalizedName[groupKey] = renderer
            }
        }

        return byNormalizedName.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - SSDP M-SEARCH for UPnP / DLNA & OpenHome MediaRenderers

    /// Runs blocking POSIX UDP M-SEARCH strictly on `ssdpQueue` (never on Swift concurrency cooperative pool).
    private func probeSSDPUPnPRenderers() {
        let searchTargets: [(String, NetworkRendererProtocol)] = [
            ("urn:schemas-upnp-org:device:MediaRenderer:1", .upnpDLNA),
            ("urn:av-openhome-org:device:Source:1", .openHome)
        ]

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return }
        defer { close(sock) }

        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var destAddr = sockaddr_in()
        destAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destAddr.sin_family = sa_family_t(AF_INET)
        destAddr.sin_port = in_port_t(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &destAddr.sin_addr)

        for (st, _) in searchTargets {
            guard !ssdpCancelled.load(ordering: .acquiring) else { return }
            let request =
                "M-SEARCH * HTTP/1.1\r\n" +
                "HOST: 239.255.255.250:1900\r\n" +
                "MAN: \"ssdp:discover\"\r\n" +
                "MX: 2\r\n" +
                "ST: \(st)\r\n\r\n"
            let bytes = Array(request.utf8)
            _ = bytes.withUnsafeBytes { buf in
                withUnsafePointer(to: &destAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        sendto(sock, buf.baseAddress, buf.count, 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        let deadline = Date().addingTimeInterval(2.5)
        var recvBuffer = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline && !ssdpCancelled.load(ordering: .acquiring) {
            var senderAddr = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &senderAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    recvfrom(sock, &recvBuffer, recvBuffer.count, 0, sockPtr, &senderLen)
                }
            }
            if received <= 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    continue
                }
                break
            }

            let payload = String(decoding: recvBuffer[0..<received], as: UTF8.self)
            var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &senderAddr.sin_addr, &ipBuffer, socklen_t(INET_ADDRSTRLEN))
            let senderHost = String(cString: ipBuffer)

            if let renderer = Self.parseSSDPResponse(payload, host: senderHost) {
                let snapshot = recordDiscoveredRenderer(renderer)
                onRenderersChanged?(snapshot)
            }
        }
    }

    private func recordDiscoveredRenderer(_ renderer: NetworkAudioRenderer) -> [NetworkAudioRenderer] {
        lock.withLock {
            renderersByKey[renderer.id] = renderer
            return deduplicatedSortedRenderersLocked()
        }
    }

    /// Parses an SSDP HTTP response into a `NetworkAudioRenderer`.
    public static func parseSSDPResponse(_ response: String, host: String) -> NetworkAudioRenderer? {
        var headers: [String: String] = [:]
        for line in response.components(separatedBy: "\r\n") {
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        guard let st = headers["st"] else { return nil }
        let proto: NetworkRendererProtocol
        if st.lowercased().contains("openhome") {
            proto = .openHome
        } else if st.lowercased().contains("mediarenderer") {
            proto = .upnpDLNA
        } else {
            return nil
        }

        let location = headers["location"]
        let server = headers["server"]
        let usn = headers["usn"] ?? "\(host)-\(st)"
        let urlPort = location.flatMap { URL(string: $0)?.port }
        let displayName = server?.split(separator: " ").first.map(String.init) ?? "\(proto.displayName) (\(host))"

        return NetworkAudioRenderer(
            id: "ssdp|\(usn)",
            name: displayName,
            rendererProtocol: proto,
            serviceType: st,
            domain: "lan",
            host: host,
            port: urlPort,
            model: server,
            locationURL: location,
            supportsLossless: true,
            txtRecords: headers
        )
    }
}
