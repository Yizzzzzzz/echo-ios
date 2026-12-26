import Foundation
import Darwin
import OSLog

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
    case invalidAddress
    case invalidDescription
    case invalidEndpoint
    case descriptionTimeout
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
        case .invalidAddress:
            return "请输入有效的 IPv4 地址、IPv4 加端口或 HTTP(S) 描述地址。"
        case .invalidDescription:
            return "设备描述 XML 解析失败，请检查描述地址。"
        case .invalidEndpoint:
            return "设备声明了 AVTransport，但控制地址无效。"
        case .descriptionTimeout:
            return "设备描述请求超时，请检查设备是否在线。"
        case .notARenderer:
            return "设备不支持 DLNA 投屏（未找到 AVTransport 服务）。"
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
        let text = String(decoding: data, as: UTF8.self)
        var headers: [String: String] = [:]
        var location: URL?
        for line in text.split(whereSeparator: { $0.isNewline }) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "location", location == nil { location = httpURL(value) }
            if headers[key] == nil { headers[key] = value }
        }
        guard let location else { return nil }
        return SsdpResponse(location: location, usn: headers["usn"], searchTarget: headers["st"])
    }

    static func httpURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("\u{fffd}"), !value.contains(where: { $0.isNewline }),
              var parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, !host.contains(where: { $0.isWhitespace }),
              parts.user == nil, parts.password == nil, (1...65535).contains(parts.port ?? 80) else { return nil }
        // URLComponents may accept an empty port or an invalid numeric host.
        let authority = value.dropFirst(scheme.count + 3).prefix { !"/?#".contains($0) }
        guard !authority.hasSuffix(":") else { return nil }
        if host.allSatisfy({ $0.isNumber || $0 == "." }), !isUnicastIPv4(host) { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.fragment = nil
        return parts.url
    }

    static func isUnicastIPv4(_ address: String) -> Bool {
        var ip = in_addr()
        guard inet_pton(AF_INET, address, &ip) == 1,
              let first = Int(address.prefix { $0 != "." }) else { return false }
        return (1..<224).contains(first) && first != 127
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
        if let absolute = URL(string: trimmed), absolute.scheme != nil { return httpURL(trimmed) }
        let base = urlBase.flatMap { URL(string: $0, relativeTo: location) }
            .flatMap { httpURL($0.absoluteString) } ?? location
        return URL(string: trimmed, relativeTo: base).flatMap { httpURL($0.absoluteString) }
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

    private func versions(_ name: String) -> [(key: String, value: String)] {
        services.filter { entry in
            let fields = entry.key.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count >= 3, fields[fields.count - 2].lowercased() == name.lowercased(),
                  let version = Int(fields[fields.count - 1]) else { return false }
            return version > 0
        }.sorted { lhs, rhs in
            let left = Int(lhs.key.split(separator: ":").last ?? "") ?? 0
            let right = Int(rhs.key.split(separator: ":").last ?? "") ?? 0
            return left > right
        }
    }

    var hasAVTransport: Bool { !versions("AVTransport").isEmpty }

    func device(location: URL, isManual: Bool) -> DlnaDevice? {
        func endpoint(_ name: String) -> (type: String, url: URL)? {
            for (type, raw) in versions(name) {
                if let url = DlnaParsing.resolveControlURL(raw, urlBase: urlBase, location: location) {
                    return (type, url)
                }
            }
            return nil
        }
        guard let av = endpoint("AVTransport") else { return nil }
        let rc = endpoint("RenderingControl")
        let fallbackName = location.host.map { "投屏设备 \($0)" } ?? "投屏设备"
        return DlnaDevice(
            id: udn ?? location.absoluteString,
            name: friendlyName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? fallbackName,
            manufacturer: manufacturer?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            model: modelName?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
            location: location,
            avTransportControlURL: av.url,
            renderingControlURL: rc?.url,
            avTransportServiceType: av.type,
            renderingControlServiceType: rc?.type,
            isManual: isManual
        )
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

final class DlnaDescriptionParser: NSObject, XMLParserDelegate {
    private var result = DlnaDeviceDescription()
    private var parents: [DlnaDeviceDescription] = []
    private var candidates: [DlnaDeviceDescription] = []
    private var base: String?
    private var text = ""
    private var currentServiceType: String?
    private var currentControlURL: String?

    static func parse(_ data: Data, location: URL? = nil) -> DlnaDeviceDescription? {
        let parser = XMLParser(data: data)
        let delegate = DlnaDescriptionParser()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil else { return nil }
        let candidates = delegate.candidates.map { candidate -> DlnaDeviceDescription in
            var description = candidate
            description.urlBase = delegate.base
            return description
        }
        if let location, let usable = candidates.last(where: {
            $0.device(location: location, isManual: false) != nil
        }) { return usable }
        return candidates.last(where: { $0.hasAVTransport }) ?? candidates.last
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let local = elementName.components(separatedBy: ":").last ?? elementName
        text = ""
        if local == "device" {
            parents.append(result)
            result = DlnaDeviceDescription()
        }
        if local == "service" { currentServiceType = nil; currentControlURL = nil }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        text += String(decoding: data, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.components(separatedBy: ":").last ?? elementName
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "device":
            guard let parent = parents.popLast() else { parser.abortParsing(); return }
            candidates.append(result)
            result = parent
        case "URLBase": base = value
        case "friendlyName": if result.friendlyName == nil { result.friendlyName = value }
        case "manufacturer": if result.manufacturer == nil { result.manufacturer = value }
        case "modelName": if result.modelName == nil { result.modelName = value }
        case "UDN": if result.udn == nil { result.udn = value.nonEmpty }
        case "serviceType": currentServiceType = value
        case "controlURL": currentControlURL = value
        case "service":
            if let type = currentServiceType, result.services[type]?.isEmpty != false {
                result.services[type] = currentControlURL ?? ""
            }
            currentServiceType = nil; currentControlURL = nil
        default: break
        }
        text = ""
    }
}

// MARK: - Discovery

struct DlnaScanResult {
    var reports: [DlnaSocket.Report] = []
    var locations = 0
    var descriptionErrors: [DlnaError] = []
    var devices: [DlnaDevice] = []

    var allSendsFailed: Bool {
        reports.contains { $0.attempts > 0 } && reports.allSatisfy { $0.attempts == $0.failures }
    }
    var limited: Bool { !reports.contains { $0.attempts > $0.failures } || possiblyRestricted }
    var possiblyRestricted: Bool {
        reports.contains { $0.errors.values.contains(EPERM) || $0.errors.values.contains(EACCES) }
    }
    var message: String? {
        if !devices.isEmpty { return nil }
        if reports.isEmpty { return "未找到可用的 Wi-Fi 或有线局域网接口。" }
        if reports.allSatisfy({ $0.attempts == 0 }) {
            return possiblyRestricted
                ? "搜索接口初始化失败，可能受本地网络授权或系统组播限制。可尝试手动添加。"
                : "搜索接口初始化或绑定失败，请检查局域网连接。"
        }
        if allSendsFailed {
            return possiblyRestricted
                ? "搜索请求发送失败，可能受本地网络授权或系统组播限制。可尝试手动添加。"
                : "搜索请求发送失败，请检查局域网连接后重试。"
        }
        if reports.allSatisfy({ $0.packets == 0 }) {
            if reports.contains(where: { $0.errors["recv"] != nil || $0.errors["poll"] != nil || $0.errors["SO_ERROR"] != nil }) {
                return "接收搜索回应失败，请重新搜索。"
            }
            return "未收到设备回应，请检查同一局域网内的 DLNA 服务和设备隔离设置。"
        }
        if locations == 0 { return "收到回应，但未找到有效的设备描述地址。" }
        if descriptionErrors.count == locations, descriptionErrors.allSatisfy({ $0 == .notARenderer }) {
            return DlnaError.notARenderer.errorDescription
        }
        if let reason = Self.readFailure(descriptionErrors)?.errorDescription {
            return "设备描述读取失败。" + reason
        }
        return "设备描述读取失败，请检查设备地址、HTTP 服务和描述文件。"
    }

    static func readFailure(_ errors: [DlnaError]) -> DlnaError? {
        // Prefer a concrete response over silent probes. A single non-renderer
        // cannot establish that the other failed endpoints lack AVTransport.
        if errors.contains(.invalidEndpoint) { return .invalidEndpoint }
        if errors.contains(.invalidDescription) { return .invalidDescription }
        if errors.contains(.descriptionTimeout) { return .descriptionTimeout }
        return errors.first { $0 != .notARenderer }
    }

    mutating func merge(_ device: DlnaDevice) {
        if device.isManual {
            devices.removeAll { $0.id == device.id || $0.location == device.location }
        } else if devices.contains(where: { $0.id == device.id || $0.location == device.location }) {
            return
        }
        devices.append(device)
    }
}

struct DlnaManualAddress {
    let host: String
    let url: URL?
    let port: Int?

    init?(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let full = DlnaParsing.httpURL(value), let name = full.host {
            host = name
            port = full.port
            url = full
            return
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard let first = parts.first, parts.count <= 2 else { return nil }
        let address = String(first)
        guard DlnaParsing.isUnicastIPv4(address) else { return nil }
        if parts.count == 2 {
            guard parts[1].allSatisfy(\.isNumber), let number = Int(parts[1]), (1...65535).contains(number) else { return nil }
            port = number
        } else { port = nil }
        host = address
        url = nil
    }

    private static let probes = [
        (49152, "/description.xml"), (49152, "/desc.xml"), (1400, "/xml/device_description.xml"),
        (8080, "/description.xml"), (80, "/description.xml"), (2870, "/dmr.xml"),
        (8008, "/ssdp/device-desc.xml"), (49153, "/description.xml"), (7676, "/description.xml")
    ]

    var preferred: [URL] {
        if let url { return [url] }
        guard let port else { return [] }
        var seen = Set<String>()
        return (Self.probes + [(port, "/")]).compactMap { _, path in
            guard seen.insert(path).inserted else { return nil }
            return URL(string: "http://\(host):\(port)\(path)")
        }
    }

    var fallback: [URL] {
        Self.probes.compactMap { number, path in
            number == port ? nil : URL(string: "http://\(host):\(number)\(path)")
        }
    }
}

enum DlnaDiscovery {
    static let log = Logger(subsystem: "com.kangkang.echo", category: "DLNA")
    static let mediaRendererST = "urn:schemas-upnp-org:device:MediaRenderer:1"
    static let targets = [mediaRendererST, "urn:schemas-upnp-org:service:AVTransport:1", "upnp:rootdevice", "ssdp:all"]
    static let window: TimeInterval = 6
    static func rounds(timeout: TimeInterval) -> [TimeInterval] {
        timeout > 2 ? [0, timeout / 3, timeout * 2 / 3] : [0, timeout / 2]
    }

    static func descriptionTimeout(remaining: TimeInterval) -> TimeInterval? {
        guard remaining > 0 else { return nil }
        return min(3, max(1.5, remaining))
    }

    enum Event {
        case location(URL)
        case finished(DlnaSocket.Report)
    }

    static func scan(onDevice: @escaping @MainActor @Sendable (DlnaDevice) -> Void) async -> DlnaScanResult {
        let links = await DlnaNetwork.interfaces()
        guard !links.isEmpty, !Task.isCancelled else { return DlnaScanResult() }
        let (events, sink) = AsyncStream<Event>.makeStream()
        let start = ProcessInfo.processInfo.systemUptime
        let workers = links.map { link in
            Task.detached(priority: .userInitiated) {
                log.debug("SSDP interface=\(link.name, privacy: .public) type=\(link.type, privacy: .public)")
                let report = await DlnaSocket.search(host: DlnaSocket.multicast, interface: link, timeout: window) {
                    sink.yield(.location($0))
                }
                sink.yield(.finished(report))
            }
        }
        defer { workers.forEach { $0.cancel() }; sink.finish() }

        return await collect(events, linkCount: workers.count, start: start, read: { location, timeout in
            await fetch(location, manual: false, timeout: timeout)
        }, onDevice: onDevice)
    }

    static func collect(_ events: AsyncStream<Event>, linkCount: Int, start: TimeInterval,
                        read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>,
                        onDevice: @escaping @MainActor @Sendable (DlnaDevice) -> Void) async -> DlnaScanResult {
        await withTaskGroup(of: Result<DlnaDevice, DlnaError>.self) { group in
            var result = DlnaScanResult()
            var seen = Set<URL>()
            var pending = 0
            func collect(_ response: Result<DlnaDevice, DlnaError>?) {
                if case .success(let device) = response { result.merge(device) }
                if case .failure(let error) = response { result.descriptionErrors.append(error) }
            }
            scanEvents: for await event in events {
                if Task.isCancelled { break }
                switch event {
                case .finished(let report):
                    result.reports.append(report)
                    if result.reports.count == linkCount { break scanEvents }
                case .location(let location):
                    guard !seen.contains(location) else { continue }
                    if pending == 8 { collect(await group.next()); pending -= 1 }
                    let remaining = window - (ProcessInfo.processInfo.systemUptime - start)
                    guard !Task.isCancelled, let timeout = descriptionTimeout(remaining: remaining) else { continue }
                    seen.insert(location)
                    pending += 1
                    group.addTask {
                        let response = await read(location, timeout)
                        if case .success(let device) = response, !Task.isCancelled { await onDevice(device) }
                        return response
                    }
                }
            }
            for await response in group { collect(response) }
            result.locations = seen.count
            log.info("locations=\(seen.count) renderers=\(result.devices.count)")
            return result
        }
    }

    static func manualDevice(input: String) async throws -> DlnaDevice {
        try await manualDevice(input: input, unicast: { host in
            var urls = Set<URL>()
            _ = await DlnaSocket.search(host: host, interface: nil, timeout: 2) { urls.insert($0) }
            return Array(urls)
        }, read: { url, timeout in
            await fetch(url, manual: true, timeout: timeout)
        })
    }

    static func manualDevice(input: String, unicast: (String) async -> [URL],
                             read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>)
        async throws -> DlnaDevice {
        guard let address = DlnaManualAddress(input) else { throw DlnaError.invalidAddress }
        try Task.checkCancellation()
        // A full description URL identifies one exact resource, including its query.
        if let url = address.url {
            let response = await read(url, 4)
            try Task.checkCancellation()
            return try response.get()
        }
        var errors: [DlnaError] = []
        var tried = Set<URL>()
        for stage in 0...2 {
            try Task.checkCancellation()
            let candidates: [URL]
            switch stage {
            case 0: candidates = address.preferred
            case 1: candidates = await unicast(address.host)
            default: candidates = address.fallback
            }
            try Task.checkCancellation()
            let urls = candidates.filter { tried.insert($0).inserted }
            guard !urls.isEmpty else { continue }
            let probe = await firstDevice(urls, read: read)
            try Task.checkCancellation()
            if let device = probe.device { return device }
            errors.append(contentsOf: probe.errors)
        }
        throw DlnaScanResult.readFailure(errors) ?? DlnaError.notARenderer
    }

    private static func firstDevice(_ urls: [URL],
                                    read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>)
        async -> (device: DlnaDevice?, errors: [DlnaError]) {
        await withTaskGroup(of: Result<DlnaDevice, DlnaError>.self) { group in
            var errors: [DlnaError] = []
            var remaining = urls.makeIterator()
            for _ in 0..<min(8, urls.count) {
                if let url = remaining.next() { group.addTask { await read(url, 2.5) } }
            }
            while let response = await group.next() {
                if Task.isCancelled { break }
                switch response {
                case .success(let device):
                    group.cancelAll()
                    return (device, [])
                case .failure(let error):
                    errors.append(error)
                    if let url = remaining.next() { group.addTask { await read(url, 2.5) } }
                }
            }
            return (nil, errors)
        }
    }

    static func fetch(_ location: URL, manual: Bool, timeout: TimeInterval) async -> Result<DlnaDevice, DlnaError> {
        var request = URLRequest(url: location, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Echo/1.0 UPnP/1.1", forHTTPHeaderField: "User-Agent")
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            log.debug("description HTTP=\(status) elapsedMs=\(ms)")
            guard (200...299).contains(status) else { return .failure(.httpStatus(status)) }
            guard let endpoint = DlnaParsing.httpURL((response.url ?? location).absoluteString) else {
                return .failure(.invalidAddress)
            }
            return parseDescription(data, location: endpoint, manual: manual)
        } catch {
            let code = (error as NSError).code
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            log.debug("description transport error=\(code) elapsedMs=\(ms)")
            if (error as? URLError)?.code == .timedOut { return .failure(.descriptionTimeout) }
            return .failure(.deviceUnreachable("设备描述请求失败，错误码 \(code)"))
        }
    }

    static func parseDescription(_ data: Data, location: URL, manual: Bool) -> Result<DlnaDevice, DlnaError> {
        guard let description = DlnaDescriptionParser.parse(data, location: location) else {
            log.debug("invalid description XML")
            return .failure(.invalidDescription)
        }
        guard description.hasAVTransport else {
            log.debug("XML valid, missing AVTransport")
            return .failure(.notARenderer)
        }
        guard let device = description.device(location: location, isManual: manual) else {
            log.debug("invalid AVTransport endpoint")
            return .failure(.invalidEndpoint)
        }
        log.debug("XML valid, AVTransport ready")
        return .success(device)
    }
}

/// Persist only the verified description endpoint and identity. Control
/// endpoints and service versions are read again from the device each time.
struct DlnaSavedDevice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let location: URL

    init(_ device: DlnaDevice) {
        id = device.id
        name = device.name
        location = device.location
    }

    func matches(_ device: DlnaDevice) -> Bool { device.id == id }
}

struct DlnaDeviceList {
    private(set) var generation = 0
    private(set) var current = DlnaScanResult()
    private var removed = Set<String>()

    mutating func begin() -> Int {
        generation &+= 1
        current = DlnaScanResult()
        removed.removeAll()
        return generation
    }

    mutating func accept(_ device: DlnaDevice, generation token: Int) {
        guard token == generation, !removed.contains(device.id) else { return }
        // A verification started by the scan must not overwrite a subsequent
        // explicit add or reconnect, even if the UDN is unchanged.
        guard !current.devices.contains(where: {
            $0.isManual && ($0.id == device.id || $0.location == device.location)
        }) else { return }
        current.merge(device)
    }

    mutating func forget(_ id: String) {
        removed.insert(id)
        current.devices.removeAll { $0.id == id }
    }

    mutating func add(_ device: DlnaDevice) {
        removed.remove(device.id)
        current.merge(device)
    }
}
