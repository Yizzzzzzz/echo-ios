import Foundation
import Darwin

// MARK: - Models

/// A DLNA/UPnP MediaRenderer discovered on the LAN (or added manually by IP).
struct DlnaDevice: Identifiable, Equatable, Sendable {
    /// USN/UDN when available, otherwise the description URL. Stable per device.
    let id: String
    let name: String
    let manufacturer: String?
    let model: String?
    /// Device description XML URL (SSDP LOCATION).
    let location: URL
    let avTransportControlURL: URL
    let renderingControlURL: URL?
    /// Exact serviceType strings from the description (version preserved,
    /// e.g. AVTransport:2); SOAPACTION/envelope must echo these verbatim.
    let avTransportServiceType: String
    let renderingControlServiceType: String?
    let isManual: Bool

    var host: String { location.host ?? "" }

    var subtitle: String {
        let parts = [manufacturer, model, host].compactMap { $0 }.filter { !$0.isEmpty }
        // Drop a manufacturer that is already contained in the model string.
        var seen: [String] = []
        for part in parts where !seen.contains(where: { $0.localizedCaseInsensitiveContains(part) }) {
            seen.append(part)
        }
        return seen.joined(separator: " · ")
    }
}

enum DlnaError: LocalizedError, Equatable {
    case noLocalNetwork
    case deviceUnreachable(String)
    case notARenderer
    case soapFault(String)
    case httpStatus(Int)
    case proxyFailed
    case noSong

    var errorDescription: String? {
        switch self {
        case .noLocalNetwork:
            return "没有连上局域网，请确认手机和投屏设备在同一个 Wi-Fi 下。"
        case .deviceUnreachable(let detail):
            return "连不上这个设备（\(detail)），请确认它已开机并和手机在同一网络。"
        case .notARenderer:
            return "这个地址不是支持 DLNA 投屏的设备。"
        case .soapFault(let detail):
            return "设备拒绝了投屏请求：\(detail)"
        case .httpStatus(let code):
            return "设备返回了错误（\(code)），请稍后再试。"
        case .proxyFailed:
            return "本机转发服务启动失败，请重试。"
        case .noSong:
            return "当前没有可投屏的歌曲，请先播放一首歌。"
        }
    }
}

// MARK: - SSDP response parsing (pure, unit-tested)

struct SsdpResponse: Equatable {
    let location: URL
    let usn: String?
    let searchTarget: String?
}

enum DlnaParsing {
    /// Parses one SSDP HTTP-like response datagram. Returns nil without a usable LOCATION.
    static func parseSsdpResponse(_ data: Data) -> SsdpResponse? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var headers: [String: String] = [:]
        for line in text.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[key] == nil { headers[key] = value }
        }
        guard let locationString = headers["location"],
              let location = URL(string: locationString),
              location.scheme == "http" || location.scheme == "https" else { return nil }
        return SsdpResponse(location: location, usn: headers["usn"], searchTarget: headers["st"])
    }

    static func mSearchRequest(host: String, searchTarget: String) -> String {
        "M-SEARCH * HTTP/1.1\r\n" +
        "HOST: \(host):1900\r\n" +
        "MAN: \"ssdp:discover\"\r\n" +
        "MX: 2\r\n" +
        "ST: \(searchTarget)\r\n" +
        "USER-AGENT: iOS/17 UPnP/1.1 Echo/1.0\r\n" +
        "\r\n"
    }

    /// Resolves a possibly-relative UPnP controlURL against URLBase (preferred) or LOCATION.
    static func resolveControlURL(_ controlURL: String, urlBase: String?, location: URL) -> URL? {
        let trimmed = controlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil { return absolute }
        let base = urlBase.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? location
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }
}

// MARK: - Device description XML parsing (pure, unit-tested)

struct DlnaDeviceDescription: Equatable {
    var friendlyName: String?
    var manufacturer: String?
    var modelName: String?
    var udn: String?
    var urlBase: String?
    /// serviceType -> controlURL (raw, unresolved)
    var services: [String: String] = [:]

    func device(location: URL, isManual: Bool) -> DlnaDevice? {
        guard let avService = services.first(where: { $0.key.contains(":AVTransport:") }),
              let avURL = DlnaParsing.resolveControlURL(avService.value, urlBase: urlBase, location: location)
        else { return nil }
        let rcService = services.first(where: { $0.key.contains(":RenderingControl:") })
        let rcURL = rcService
            .flatMap { DlnaParsing.resolveControlURL($0.value, urlBase: urlBase, location: location) }
        let fallbackName = location.host.map { "投屏设备 \($0)" } ?? "投屏设备"
        return DlnaDevice(
            id: udn ?? location.absoluteString,
            name: friendlyName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? fallbackName,
            manufacturer: manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            model: modelName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            location: location,
            avTransportControlURL: avURL,
            renderingControlURL: rcURL,
            avTransportServiceType: avService.key,
            renderingControlServiceType: rcURL == nil ? nil : rcService?.key,
            isManual: isManual
        )
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

final class DlnaDescriptionParser: NSObject, XMLParserDelegate {
    private var result = DlnaDeviceDescription()
    private var stack: [String] = []
    private var text = ""
    private var currentServiceType: String?
    private var currentControlURL: String?
    private var sawDevice = false

    static func parse(_ data: Data) -> DlnaDeviceDescription? {
        let parser = XMLParser(data: data)
        let delegate = DlnaDescriptionParser()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse(), delegate.sawDevice else { return nil }
        return delegate.result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let local = elementName.components(separatedBy: ":").last ?? elementName
        stack.append(local)
        text = ""
        if local == "device" { sawDevice = true }
        if local == "service" { currentServiceType = nil; currentControlURL = nil }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.components(separatedBy: ":").last ?? elementName
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "URLBase": if result.urlBase == nil { result.urlBase = value }
        case "friendlyName": if result.friendlyName == nil { result.friendlyName = value }
        case "manufacturer": if result.manufacturer == nil { result.manufacturer = value }
        case "modelName": if result.modelName == nil { result.modelName = value }
        case "UDN": if result.udn == nil { result.udn = value }
        case "serviceType": currentServiceType = value
        case "controlURL": currentControlURL = value
        case "service":
            if let type = currentServiceType, let control = currentControlURL,
               result.services[type] == nil {
                result.services[type] = control
            }
            currentServiceType = nil; currentControlURL = nil
        default: break
        }
        if !stack.isEmpty { stack.removeLast() }
        text = ""
    }
}

// MARK: - Local network interfaces

enum DlnaNetwork {
    struct InterfaceInfo {
        let address: String
        let broadcast: String?
        let isWiFi: Bool
    }

    /// IPv4 interfaces that are up and not loopback; Wi-Fi (en0) first.
    static func ipv4Interfaces() -> [InterfaceInfo] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var results: [InterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            guard let address = ipv4String(sin.sin_addr) else { continue }
            var broadcast: String?
            if let maskPtr = current.pointee.ifa_netmask {
                let mask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let bcast = in_addr(s_addr: sin.sin_addr.s_addr | ~mask.sin_addr.s_addr)
                broadcast = ipv4String(bcast)
            }
            results.append(InterfaceInfo(address: address, broadcast: broadcast, isWiFi: name == "en0"))
        }
        return results.sorted { $0.isWiFi && !$1.isWiFi }
    }

    static func lanIPAddress() -> String? { ipv4Interfaces().first?.address }

    private static func ipv4String(_ addr: in_addr) -> String? {
        var copy = addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &copy, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }
}

// MARK: - Discovery

/// Outcome of one SSDP scan, including send-side failures so the UI can tell
/// "no device answered" apart from "the OS would not let us ask at all".
struct DlnaScanResult {
    let devices: [DlnaDevice]
    let sendAttempts: Int
    let sendFailures: Int
    /// True when every sendto (multicast + broadcast) failed: almost always
    /// the missing multicast entitlement (unobtainable for sideloaded builds)
    /// and/or denied Local Network permission. Manual IP add still works
    /// because it is plain unicast.
    var allSendsFailed: Bool { sendAttempts > 0 && sendFailures >= sendAttempts }
    /// True when the multicast sends specifically failed (entitlement), even
    /// if broadcast went out. Auto-discovery is then unreliable by design.
    let multicastSendFailed: Bool
}

enum DlnaDiscovery {
    static let mediaRendererST = "urn:schemas-upnp-org:device:MediaRenderer:1"

    /// SSDP scan (~4s): multicast first, subnet broadcast as fallback for builds
    /// without the multicast entitlement. Never throws; empty means "none found".
    /// NOTE: iOS requires the com.apple.developer.networking.multicast
    /// entitlement for multicast sendto, which sideloaded builds cannot get;
    /// we deliberately do NOT fake it — failures are reported via the result
    /// and the UI guides the user to manual IP add instead.
    static func scan(timeout: TimeInterval = 4) async -> DlnaScanResult {
        let interfaces = DlnaNetwork.ipv4Interfaces()
        var destinations = ["239.255.255.250"]
        for iface in interfaces {
            if let broadcast = iface.broadcast, !destinations.contains(broadcast) {
                destinations.append(broadcast)
            }
        }
        if !destinations.contains("255.255.255.255") { destinations.append("255.255.255.255") }

        let search = await Task.detached(priority: .userInitiated) {
            ssdpSearch(destinations: destinations,
                       searchTargets: [mediaRendererST, "ssdp:all"],
                       timeout: timeout)
        }.value
        let responses = search.responses

        // Dedupe by LOCATION; prefer the MediaRenderer response for the same host.
        var byLocation: [String: SsdpResponse] = [:]
        for response in responses {
            let key = response.location.absoluteString
            if let existing = byLocation[key] {
                if existing.searchTarget != mediaRendererST, response.searchTarget == mediaRendererST {
                    byLocation[key] = response
                }
            } else {
                byLocation[key] = response
            }
        }
        let devices = await fetchDevices(locations: Array(byLocation.values), isManual: false)
        return DlnaScanResult(devices: devices,
                              sendAttempts: search.sendAttempts,
                              sendFailures: search.sendFailures,
                              multicastSendFailed: search.multicastSendFailed)
    }

    /// Manual add: accepts "192.168.1.20", "192.168.1.20:49152", or a full
    /// description URL. Tries unicast SSDP to the host first (works even when
    /// multicast is blocked), then common description endpoints.
    static func manualDevice(input: String) async throws -> DlnaDevice {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DlnaError.deviceUnreachable("地址为空") }

        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            guard let url = URL(string: trimmed) else {
                throw DlnaError.deviceUnreachable("地址格式不对")
            }
            if let device = await fetchDevice(location: url, isManual: true) { return device }
            throw DlnaError.notARenderer
        }

        let host = trimmed.components(separatedBy: "/").first ?? trimmed
        let hostOnly = host.components(separatedBy: ":").first ?? host

        // 1) Unicast M-SEARCH straight at the device.
        let responses = await Task.detached(priority: .userInitiated) {
            ssdpSearch(destinations: [hostOnly],
                       searchTargets: [mediaRendererST, "ssdp:all"],
                       timeout: 2)
        }.value.responses
        let devices = await fetchDevices(locations: responses, isManual: true)
        if let device = devices.first { return device }

        // 2) Probe well-known description endpoints (explicit port wins).
        var candidates: [URL] = []
        if host.contains(":"), let url = URL(string: "http://\(host)/description.xml") {
            candidates.append(url)
        }
        let probes: [(Int, String)] = [
            (49152, "/description.xml"), (49152, "/desc.xml"),
            (1400, "/xml/device_description.xml"), // Sonos
            (8080, "/description.xml"), (80, "/description.xml"),
            (2870, "/dmr.xml"), (8008, "/ssdp/device-desc.xml"),
            (49153, "/description.xml"), (7676, "/description.xml"),
        ]
        for (port, path) in probes {
            if let url = URL(string: "http://\(hostOnly):\(port)\(path)") { candidates.append(url) }
        }
        let probed = await withTaskGroup(of: DlnaDevice?.self) { group in
            for url in candidates {
                group.addTask { await fetchDevice(location: url, isManual: true, timeout: 2.5) }
            }
            var found: DlnaDevice?
            for await device in group where device != nil {
                found = device
                group.cancelAll()
                break
            }
            return found
        }
        if let probed { return probed }
        throw DlnaError.deviceUnreachable(hostOnly)
    }

    // MARK: Description fetching

    private static func fetchDevices(locations: [SsdpResponse], isManual: Bool) async -> [DlnaDevice] {
        await withTaskGroup(of: DlnaDevice?.self) { group in
            for response in locations {
                group.addTask { await fetchDevice(location: response.location, isManual: isManual) }
            }
            var devices: [DlnaDevice] = []
            var seenIDs = Set<String>()
            for await device in group {
                guard let device, !seenIDs.contains(device.id) else { continue }
                seenIDs.insert(device.id)
                devices.append(device)
            }
            return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    static func fetchDevice(location: URL, isManual: Bool, timeout: TimeInterval = 4) async -> DlnaDevice? {
        var request = URLRequest(url: location)
        request.timeoutInterval = timeout
        request.setValue("Echo/1.0 UPnP/1.1", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              let description = DlnaDescriptionParser.parse(data) else { return nil }
        return description.device(location: location, isManual: isManual)
    }

    // MARK: SSDP over BSD UDP socket

    struct SsdpSearchOutcome {
        var responses: [SsdpResponse] = []
        var sendAttempts = 0
        var sendFailures = 0
        var multicastSendFailed = false
    }

    /// Blocking; call from a detached task. Sends each ST to each destination
    /// twice (UDP loss) and collects responses until the deadline. Every
    /// sendto result is checked: without the multicast entitlement the
    /// multicast sends fail (EPERM/EACCES) while broadcast/unicast may work.
    static func ssdpSearch(destinations: [String], searchTargets: [String],
                           timeout: TimeInterval) -> SsdpSearchOutcome {
        var outcome = SsdpSearchOutcome()
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            outcome.sendAttempts = destinations.count * searchTargets.count * 2
            outcome.sendFailures = outcome.sendAttempts
            outcome.multicastSendFailed = destinations.contains("239.255.255.250")
            return outcome
        }
        defer { close(fd) }

        var enable: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enable, socklen_t(MemoryLayout<Int32>.size))
        var ttl: Int32 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))

        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            outcome.sendAttempts = destinations.count * searchTargets.count * 2
            outcome.sendFailures = outcome.sendAttempts
            outcome.multicastSendFailed = destinations.contains("239.255.255.250")
            return outcome
        }

        for destination in destinations {
            for st in searchTargets {
                let payload = Array(DlnaParsing.mSearchRequest(host: destination, searchTarget: st).utf8)
                var target = sockaddr_in()
                target.sin_family = sa_family_t(AF_INET)
                target.sin_port = UInt16(1900).bigEndian
                target.sin_addr = in_addr(s_addr: inet_addr(destination))
                for _ in 0..<2 {
                    let sent = payload.withUnsafeBufferPointer { buffer in
                        withUnsafePointer(to: &target) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(fd, buffer.baseAddress, buffer.count, 0, $0,
                                       socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                    outcome.sendAttempts += 1
                    if sent < 0 {
                        outcome.sendFailures += 1
                        if destination == "239.255.255.250" {
                            outcome.multicastSendFailed = true
                        }
                    }
                }
            }
        }

        // Nothing could be sent: don't sit out the whole timeout.
        if outcome.sendAttempts > 0, outcome.sendFailures >= outcome.sendAttempts {
            return outcome
        }
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { break }
            let count = recv(fd, &buffer, buffer.count, 0)
            if count > 0, let response = DlnaParsing.parseSsdpResponse(Data(buffer[0..<count])) {
                outcome.responses.append(response)
            }
        }
        return outcome
    }
}
