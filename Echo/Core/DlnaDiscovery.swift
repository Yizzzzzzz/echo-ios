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

struct SsdpResponse: Equatable, Sendable {
    let location: URL
    let usn: String?
    let searchTarget: String?
}

/// 按 LOCATION 聚合同一设备的多次 SSDP 回应（如先收到 upnp:rootdevice、后收到 MediaRenderer/AVTransport），
/// 允许后续回应提升优先级，并分批输出优先渲染器候选与次级候选。
struct DlnaSsdpCandidate: Equatable, Sendable {
    let location: URL
    var searchTargets: Set<String> = []
    var usns: Set<String> = []
    let order: Int

    var isRendererPriority: Bool {
        searchTargets.contains(where: Self.matchesRendererHint)
            || usns.contains(where: Self.matchesRendererHint)
    }

    static func matchesRendererHint(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains("MediaRenderer")
            || value.localizedCaseInsensitiveContains("AVTransport")
    }
}

struct DlnaSsdpCandidateCollector: Sendable {
    private var byLocation: [URL: DlnaSsdpCandidate] = [:]
    private var nextOrder = 0

    mutating func ingest(_ response: SsdpResponse) {
        if var existing = byLocation[response.location] {
            if let st = response.searchTarget?.trimmingCharacters(in: .whitespacesAndNewlines), !st.isEmpty {
                existing.searchTargets.insert(st)
            }
            if let usn = response.usn?.trimmingCharacters(in: .whitespacesAndNewlines), !usn.isEmpty {
                existing.usns.insert(usn)
            }
            byLocation[response.location] = existing
        } else {
            var candidate = DlnaSsdpCandidate(location: response.location, order: nextOrder)
            nextOrder += 1
            if let st = response.searchTarget?.trimmingCharacters(in: .whitespacesAndNewlines), !st.isEmpty {
                candidate.searchTargets.insert(st)
            }
            if let usn = response.usn?.trimmingCharacters(in: .whitespacesAndNewlines), !usn.isEmpty {
                candidate.usns.insert(usn)
            }
            byLocation[response.location] = candidate
        }
    }

    func partitionedLocations() -> (prioritized: [URL], secondary: [URL]) {
        let ordered = byLocation.values.sorted { $0.order < $1.order }
        var prioritized: [URL] = []
        var secondary: [URL] = []
        for candidate in ordered {
            if candidate.isRendererPriority {
                prioritized.append(candidate.location)
            } else {
                secondary.append(candidate.location)
            }
        }
        return (prioritized, secondary)
    }

    /// Renderer / AVTransport 候选作为第一批，其余 LOCATION 作为第二批。
    func batches() -> [[URL]] {
        let (prioritized, secondary) = partitionedLocations()
        return [prioritized, secondary].filter { !$0.isEmpty }
    }

    var allLocationsOrdered: [URL] {
        let (prioritized, secondary) = partitionedLocations()
        return prioritized + secondary
    }
}

enum DlnaSavedRecoveryResult: Equatable, Sendable {
    case matched(DlnaDevice, locationChanged: Bool)
    case mismatchedDevice
    case failed(DlnaError)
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

    static func mSearchRequest(host: String = DlnaSocket.multicast, searchTarget: String, mx: Int = 2) -> String {
        let clampedMX = max(1, mx)
        return "M-SEARCH * HTTP/1.1\r\n" +
        "HOST: \(host):1900\r\n" +
        "MAN: \"ssdp:discover\"\r\n" +
        "MX: \(clampedMX)\r\n" +
        "ST: \(searchTarget)\r\n" +
        "USER-AGENT: iOS/17 UPnP/1.1 Echo/1.0\r\n" +
        "\r\n"
    }

    /// 单播 M-SEARCH 报文：HOST 头固定使用标准 SSDP 组播地址 239.255.255.250:1900，
    /// 兼容 Windows UPnP Device Host 及严格校验 HOST 头的渲染器；自动轻扫默认使用 MX: 1 对齐 1.5s 末尾收包窗。
    static func unicastMSearchRequest(searchTarget: String, mx: Int = DlnaDiscovery.unicastSweepMX) -> String {
        mSearchRequest(host: DlnaSocket.multicast, searchTarget: searchTarget, mx: mx)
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

struct DlnaManualDiagnostic: Equatable, Sendable {
    let input: String
    let targetHost: String
    let unicastReport: DlnaSocket.Report?
    let unicastLocations: [String]
    let httpProbesTried: Int
    let failureReason: String?

    var summaryLines: [String] {
        var lines: [String] = ["手动目标：\(input)"]
        if let report = unicastReport {
            var line = "单播 M-SEARCH (\(targetHost):1900)：发包 \(report.attempts) / 失败 \(report.failures) / 回包 \(report.packets) / LOCATION \(unicastLocations.count)"
            let errText = DlnaScanResult.formatErrors(report.errors)
            if !errText.isEmpty { line += " · \(errText)" }
            lines.append(line)
        }
        if httpProbesTried > 0 {
            lines.append("HTTP 描述探测：已尝试 \(httpProbesTried) 个入口")
        }
        if let failureReason {
            lines.append("失败原因：\(failureReason)")
        } else {
            lines.append("结果：验证成功")
        }
        return lines
    }
}

struct DlnaScanResult {
    var interfaces: [DlnaNetwork.InterfaceInfo] = []
    var reports: [DlnaSocket.Report] = []
    var locations = 0
    var descriptionErrors: [DlnaError] = []
    var devices: [DlnaDevice] = []

    var allSendsFailed: Bool {
        reports.contains { $0.attempts > 0 } && reports.allSatisfy { $0.attempts == $0.failures }
    }
    var limited: Bool { !reports.contains { $0.attempts > $0.failures } || possiblyRestricted }
    var possiblyRestricted: Bool {
        reports.contains { $0.hasPermissionError }
    }
    var unicastPermissionDenied: Bool {
        let unicast = reports.filter { $0.stage == "unicast" }
        return !unicast.isEmpty && unicast.contains { $0.hasPermissionError }
    }
    var message: String? {
        if !devices.isEmpty { return nil }
        if reports.isEmpty { return "未找到可用的 Wi-Fi 或有线局域网接口。" }
        if reports.allSatisfy({ $0.attempts == 0 }) {
            return possiblyRestricted
                ? "搜索接口初始化失败，可能受本地网络授权或系统组播限制。授权后请重新搜索，或尝试手动添加。"
                : "搜索接口初始化或绑定失败，请检查局域网连接。"
        }
        if allSendsFailed {
            return possiblyRestricted
                ? "搜索请求发送失败，可能受本地网络授权或系统组播限制。首次授权本地网络后请重新搜索，或尝试手动添加。"
                : "搜索请求发送失败，请检查局域网连接后重试。"
        }
        if reports.allSatisfy({ $0.packets == 0 }) {
            if reports.contains(where: { $0.errors["recv"] != nil || $0.errors["poll"] != nil || $0.errors["SO_ERROR"] != nil }) {
                return "接收搜索回应失败，请重新搜索。"
            }
            if unicastPermissionDenied {
                return "未收到设备回应，本地网络权限可能未授权。请允许「本地网络」权限后重新搜索，或手动添加设备 IP。"
            }
            if possiblyRestricted {
                return "未收到设备回应（组播受限，已改用子网单播搜索）。若是首次搜索，请在允许本地网络权限后重新搜索，或手动添加设备 IP。"
            }
            return "未收到设备回应，请检查同一局域网内的 DLNA 服务、本地网络权限和设备隔离设置。"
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

    var diagnosticLines: [String] {
        var lines: [String] = []
        if interfaces.isEmpty {
            lines.append("活动局域网接口：无")
        } else {
            let desc = interfaces.map { "\($0.name) (\($0.address)/\($0.netmask))" }.joined(separator: ", ")
            lines.append("活动局域网接口：\(desc)")
        }
        for report in reports {
            let stageTitle: String
            switch report.stage {
            case "multicast": stageTitle = "组播/广播"
            case "unicast": stageTitle = "子网单播"
            default: stageTitle = report.stage
            }
            let iface = report.interfaceName.map { " [\($0)]" } ?? ""
            var line = "\(stageTitle)\(iface)：发包 \(report.attempts) / 失败 \(report.failures) / 回包 \(report.packets)"
            let errText = Self.formatErrors(report.errors)
            if !errText.isEmpty { line += " · \(errText)" }
            lines.append(line)
        }
        lines.append("LOCATION 有效 \(locations) · 描述失败 \(descriptionErrors.count) · 可用渲染器 \(devices.count)")
        if let firstErr = Self.readFailure(descriptionErrors)?.errorDescription {
            lines.append("描述异常：\(firstErr)")
        }
        return lines
    }

    static func formatErrors(_ errors: [String: Int32]) -> String {
        errors.keys.sorted().map { key in
            let code = errors[key] ?? 0
            return "\(key)=\(errnoName(code))(\(code))"
        }.joined(separator: ", ")
    }

    static func errnoName(_ code: Int32) -> String {
        switch code {
        case EPERM: return "EPERM"
        case EACCES: return "EACCES"
        case EADDRNOTAVAIL: return "EADDRNOTAVAIL"
        case ENETUNREACH: return "ENETUNREACH"
        case EHOSTUNREACH: return "EHOSTUNREACH"
        case EIO: return "EIO"
        default: return "errno"
        }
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

    /// 常见 DLNA / UPnP 渲染器描述入口，含 Windows 2869/upnphost 及安卓端验证过的端口与路径。
    /// 保持 `/description.xml` 为首项以兼容显式端口优先探测顺序。
    static let probes: [(Int, String)] = [
        (49152, "/description.xml"),
        (49152, "/desc.xml"),
        (49152, "/device.xml"),
        (2869, "/upnphost/udhisapi.dll"),
        (2869, "/description.xml"),
        (2869, "/device.xml"),
        (2869, "/upnp/description.xml"),
        (49812, "/desc.xml"),
        (49812, "/description.xml"),
        (8200, "/rootDesc.xml"),
        (8200, "/description.xml"),
        (52235, "/dmr/description.xml"),
        (52235, "/description.xml"),
        (1400, "/xml/device_description.xml"),
        (8080, "/description.xml"),
        (8080, "/device.xml"),
        (80, "/device.xml"),
        (80, "/description.xml"),
        (80, "/rootDesc.xml"),
        (80, "/dmr/description.xml"),
        (2870, "/dmr.xml"),
        (8008, "/ssdp/device-desc.xml"),
        (49153, "/description.xml"),
        (7676, "/description.xml")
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
    /// 子网单播轻扫使用的 ST：分别探测 MediaRenderer 设备类型与 ssdp:all。
    static let unicastTargets = [mediaRendererST, "ssdp:all"]
    /// UDP 收包截止窗口（秒）。
    static let window: TimeInterval = 6
    /// XML 描述验证在 UDP 收包窗之后的额外宽限窗口（秒），避免排队候选被误丢。
    static let verificationGraceWindow: TimeInterval = 3
    /// XML 验证总截止窗口（与 UDP 收包 deadline 分离）。
    static var verificationWindow: TimeInterval { window + verificationGraceWindow }
    static let maxConcurrentDescriptions = 8

    static let multicastMX = 1
    static let multicastWindow: TimeInterval = 1.5
    static let multicastRounds: [TimeInterval] = [0, 0.25]

    static let unicastSweepMX = 1
    static let unicastReceiveWindow: TimeInterval = 1.5
    static let unicastPacingMilliseconds: UInt64 = 2

    static let manualUnicastMX = 2
    static let manualUnicastRounds: [TimeInterval] = [0, 0.5]
    /// 手动单播末轮后保留完整 MX(2s) + 0.2s 网络抖动余量，避免 Windows 延迟回包漏收。
    static let manualUnicastTailWindow: TimeInterval = 2.2
    static var manualUnicastTimeout: TimeInterval {
        (manualUnicastRounds.last ?? 0) + manualUnicastTailWindow
    }

    static func rounds(timeout: TimeInterval) -> [TimeInterval] {
        timeout > 2 ? [0, timeout / 3, timeout * 2 / 3] : [0, timeout / 2]
    }

    static func descriptionTimeout(remaining: TimeInterval) -> TimeInterval? {
        guard remaining > 0 else { return nil }
        return min(3, remaining)
    }

    enum Event: Sendable {
        case location(URL)
        case candidate(url: URL, priority: Bool, receivedAt: TimeInterval)
        case stageReport(DlnaSocket.Report)
        case finished(DlnaSocket.Report)
    }

    private struct PendingCandidate: Sendable {
        let url: URL
        var priority: Bool
        let receivedAt: TimeInterval
        let order: Int
    }

    private enum CollectSignal: Sendable {
        case event(Event)
        case eventsFinished
        case fetchDone(UUID, Result<DlnaDevice, DlnaError>)
        case verificationDeadline
    }

    static func scan(onDevice: @escaping @MainActor @Sendable (DlnaDevice) -> Void) async -> DlnaScanResult {
        let links = await DlnaNetwork.interfaces()
        guard !links.isEmpty, !Task.isCancelled else { return DlnaScanResult(interfaces: links) }
        let (events, sink) = AsyncStream<Event>.makeStream()
        let start = ProcessInfo.processInfo.systemUptime
        let workers = links.map { link in
            Task.detached(priority: .userInitiated) {
                log.debug("SSDP interface=\(link.name, privacy: .public) ip=\(link.address, privacy: .public) mask=\(link.netmask, privacy: .public)")
                // 阶段 1：优先尝试组播 + 广播（MX: 1，末轮后保留 1.25s）；无 multicast entitlement 时命中 EPERM/EACCES 立即降级。
                let multicastReport = await DlnaSocket.search(
                    host: DlnaSocket.multicast,
                    interface: link,
                    timeout: multicastWindow,
                    mx: multicastMX,
                    sendRounds: multicastRounds,
                    includeBroadcast: true,
                    receiveResponse: { response in
                        let isPriority = DlnaSsdpCandidate.matchesRendererHint(response.searchTarget ?? "")
                            || DlnaSsdpCandidate.matchesRendererHint(response.usn ?? "")
                        sink.yield(.candidate(
                            url: response.location,
                            priority: isPriority,
                            receivedAt: ProcessInfo.processInfo.systemUptime
                        ))
                    },
                    receive: { _ in }
                )
                sink.yield(.stageReport(multicastReport))

                guard !Task.isCancelled else {
                    sink.yield(.finished(DlnaSocket.Report(stage: "unicast", interfaceName: link.name)))
                    return
                }

                // 阶段 2：单 UDP socket 对当前 /24 执行限速单播 M-SEARCH（MX: 1，间隔 2ms，末尾收包窗 1.5s）。
                let hosts = link.subnetUnicastHosts()
                let unicastReport = await DlnaSocket.unicastSweep(
                    hosts: hosts,
                    interface: link,
                    searchTargets: unicastTargets,
                    mx: unicastSweepMX,
                    pacingMilliseconds: unicastPacingMilliseconds,
                    receiveWindow: unicastReceiveWindow,
                    receiveResponse: { response in
                        let isPriority = DlnaSsdpCandidate.matchesRendererHint(response.searchTarget ?? "")
                            || DlnaSsdpCandidate.matchesRendererHint(response.usn ?? "")
                        sink.yield(.candidate(
                            url: response.location,
                            priority: isPriority,
                            receivedAt: ProcessInfo.processInfo.systemUptime
                        ))
                    },
                    receive: { _ in }
                )
                sink.yield(.finished(unicastReport))
            }
        }
        defer { workers.forEach { $0.cancel() }; sink.finish() }

        var result = await collect(events, linkCount: workers.count, start: start, read: { location, timeout in
            await fetch(location, manual: false, timeout: timeout)
        }, onDevice: onDevice)
        result.interfaces = links
        return result
    }

    static func collect(
        _ events: AsyncStream<Event>,
        linkCount: Int,
        start: TimeInterval,
        receiveWindow: TimeInterval = DlnaDiscovery.window,
        verificationWindow: TimeInterval = DlnaDiscovery.verificationWindow,
        read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>,
        onDevice: @escaping @MainActor @Sendable (DlnaDevice) -> Void
    ) async -> DlnaScanResult {
        let receiveDeadline = start + receiveWindow
        let verificationDeadline = start + max(receiveWindow, verificationWindow)
        let (signals, signalSink) = AsyncStream<CollectSignal>.makeStream()

        let eventForwarder = Task {
            for await event in events {
                if Task.isCancelled { break }
                signalSink.yield(.event(event))
            }
            signalSink.yield(.eventsFinished)
        }
        let deadlineTask = Task {
            let wait = verificationDeadline - ProcessInfo.processInfo.systemUptime
            if wait > 0 {
                let clamped = min(wait, 600)
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
            }
            if !Task.isCancelled {
                signalSink.yield(.verificationDeadline)
            }
        }

        return await withTaskCancellationHandler {
            var result = DlnaScanResult()
            var started = Set<URL>()
            var queued: [URL: PendingCandidate] = [:]
            var nextOrder = 0
            var activeTasks: [UUID: Task<Void, Never>] = [:]
            var finishedLinks = 0
            var eventsComplete = (linkCount <= 0)

            defer {
                eventForwarder.cancel()
                deadlineTask.cancel()
                for task in activeTasks.values { task.cancel() }
                signalSink.finish()
            }

            func popNextCandidate() -> PendingCandidate? {
                guard let best = queued.values.min(by: { lhs, rhs in
                    if lhs.priority != rhs.priority { return lhs.priority }
                    return lhs.order < rhs.order
                }) else { return nil }
                queued.removeValue(forKey: best.url)
                return best
            }

            func launchAvailable() {
                while !Task.isCancelled && activeTasks.count < maxConcurrentDescriptions {
                    let remaining = verificationDeadline - ProcessInfo.processInfo.systemUptime
                    guard let timeout = descriptionTimeout(remaining: remaining) else {
                        queued.removeAll()
                        break
                    }
                    guard let next = popNextCandidate() else { break }
                    started.insert(next.url)
                    let taskID = UUID()
                    let url = next.url
                    let task = Task {
                        let response = await read(url, timeout)
                        if case .success(let device) = response, !Task.isCancelled {
                            await onDevice(device)
                        }
                        signalSink.yield(.fetchDone(taskID, response))
                    }
                    activeTasks[taskID] = task
                }
            }

            func ingestCandidate(url: URL, priority: Bool, receivedAt: TimeInterval) {
                guard receivedAt < receiveDeadline else { return }
                guard !started.contains(url) else { return }
                if var existing = queued[url] {
                    if priority && !existing.priority {
                        existing.priority = true
                        queued[url] = existing
                    }
                } else {
                    queued[url] = PendingCandidate(
                        url: url,
                        priority: priority,
                        receivedAt: receivedAt,
                        order: nextOrder
                    )
                    nextOrder += 1
                }
                launchAvailable()
            }

            signalLoop: for await signal in signals {
                if Task.isCancelled { break signalLoop }
                switch signal {
                case .event(let event):
                    switch event {
                    case .stageReport(let report):
                        result.reports.append(report)
                    case .finished(let report):
                        result.reports.append(report)
                        finishedLinks += 1
                        if finishedLinks >= linkCount {
                            eventsComplete = true
                            eventForwarder.cancel()
                        }
                    case .location(let url):
                        ingestCandidate(url: url, priority: false, receivedAt: ProcessInfo.processInfo.systemUptime)
                    case .candidate(let url, let priority, let receivedAt):
                        ingestCandidate(url: url, priority: priority, receivedAt: receivedAt)
                    }
                case .eventsFinished:
                    eventsComplete = true
                case .fetchDone(let taskID, let response):
                    activeTasks.removeValue(forKey: taskID)
                    switch response {
                    case .success(let device): result.merge(device)
                    case .failure(let error): result.descriptionErrors.append(error)
                    }
                    launchAvailable()
                case .verificationDeadline:
                    queued.removeAll()
                    eventForwarder.cancel()
                    for task in activeTasks.values { task.cancel() }
                    activeTasks.removeAll()
                    break signalLoop
                }
                if eventsComplete && queued.isEmpty && activeTasks.isEmpty {
                    break signalLoop
                }
            }

            result.locations = started.count
            log.info("locations=\(started.count) renderers=\(result.devices.count)")
            return result
        } onCancel: {
            eventForwarder.cancel()
            deadlineTask.cancel()
            signalSink.finish()
        }
    }

    static func unicastDiscoverCandidates(
        host: String,
        timeout: TimeInterval = manualUnicastTimeout,
        mx: Int = manualUnicastMX,
        sendRounds: [TimeInterval] = manualUnicastRounds,
        port: UInt16 = 1900,
        searchTargets: [String] = targets
    ) async -> (collector: DlnaSsdpCandidateCollector, report: DlnaSocket.Report) {
        var collector = DlnaSsdpCandidateCollector()
        let report = await DlnaSocket.search(
            host: host,
            interface: nil,
            timeout: timeout,
            mx: mx,
            sendRounds: sendRounds,
            port: port,
            searchTargets: searchTargets,
            receiveResponse: { response in
                collector.ingest(response)
            },
            receive: { _ in }
        )
        return (collector, report)
    }

    static func recoverSavedDevice(
        _ entry: DlnaSavedDevice,
        timeout: TimeInterval = 4,
        unicastBatches: (String) async -> [[URL]] = { host in
            await unicastDiscoverCandidates(host: host).collector.batches()
        },
        read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError> = { url, timeout in
            await fetch(url, manual: true, timeout: timeout)
        }
    ) async -> DlnaSavedRecoveryResult {
        let initial = await read(entry.location, timeout)
        if Task.isCancelled { return .failed(.descriptionTimeout) }
        switch initial {
        case .success(let device) where entry.matches(device):
            return .matched(device, locationChanged: false)
        case .success, .failure:
            break
        }

        // 旧 LOCATION 失败或设备变更时，仅对具备稳定 UDN 且为单播 IPv4 的已保存设备发起同 IP 单播恢复，
        // 严格按原 UDN 匹配，绝不误选同 IP 下第一个 AVTransport 设备。
        guard entry.hasStableIdentity, let host = entry.unicastIPv4Host else {
            switch initial {
            case .success: return .mismatchedDevice
            case .failure(let error): return .failed(error)
            }
        }

        let batches = await unicastBatches(host)
        if Task.isCancelled { return .failed(.descriptionTimeout) }
        var tried: Set<URL> = [entry.location]
        for batch in batches {
            let urls = batch.filter { tried.insert($0).inserted }
            guard !urls.isEmpty else { continue }
            if let matched = await firstMatchingDevice(urls, matching: { entry.matches($0) }, read: read) {
                return .matched(matched, locationChanged: matched.location != entry.location)
            }
            if Task.isCancelled { return .failed(.descriptionTimeout) }
        }

        switch initial {
        case .success: return .mismatchedDevice
        case .failure(let error): return .failed(error)
        }
    }

    static func manualDevice(input: String) async throws -> DlnaDevice {
        let outcome = await manualDeviceWithDiagnostics(input: input)
        try Task.checkCancellation()
        return try outcome.result.get()
    }

    static func manualDeviceWithDiagnostics(input: String) async -> (result: Result<DlnaDevice, DlnaError>, diagnostic: DlnaManualDiagnostic) {
        guard let address = DlnaManualAddress(input) else {
            let diag = DlnaManualDiagnostic(
                input: input, targetHost: input, unicastReport: nil,
                unicastLocations: [], httpProbesTried: 0,
                failureReason: DlnaError.invalidAddress.errorDescription
            )
            return (.failure(.invalidAddress), diag)
        }
        var unicastReport: DlnaSocket.Report?
        var unicastLocations: [String] = []
        var probesTried = 0
        do {
            let device = try await manualDevice(input: input, unicastBatches: { host in
                let discovery = await unicastDiscoverCandidates(host: host)
                unicastReport = discovery.report
                unicastLocations = discovery.collector.allLocationsOrdered.map(\.absoluteString)
                return discovery.collector.batches()
            }, read: { url, timeout in
                await fetch(url, manual: true, timeout: timeout)
            }, onProbeCount: { count in
                probesTried += count
            })
            let diag = DlnaManualDiagnostic(
                input: input, targetHost: address.host, unicastReport: unicastReport,
                unicastLocations: unicastLocations, httpProbesTried: probesTried,
                failureReason: nil
            )
            return (.success(device), diag)
        } catch let error as DlnaError {
            let diag = DlnaManualDiagnostic(
                input: input, targetHost: address.host, unicastReport: unicastReport,
                unicastLocations: unicastLocations, httpProbesTried: probesTried,
                failureReason: error.errorDescription
            )
            return (.failure(error), diag)
        } catch {
            let diag = DlnaManualDiagnostic(
                input: input, targetHost: address.host, unicastReport: unicastReport,
                unicastLocations: unicastLocations, httpProbesTried: probesTried,
                failureReason: error.localizedDescription
            )
            return (.failure(.deviceUnreachable(error.localizedDescription)), diag)
        }
    }

    static func manualDevice(input: String, unicast: (String) async -> [URL],
                             read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>,
                             onProbeCount: (Int) -> Void = { _ in })
        async throws -> DlnaDevice {
        try await manualDevice(
            input: input,
            unicastBatches: { host in
                let urls = await unicast(host)
                return urls.isEmpty ? [] : [urls]
            },
            read: read,
            onProbeCount: onProbeCount
        )
    }

    static func manualDevice(
        input: String,
        unicastBatches: (String) async -> [[URL]],
        read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>,
        onProbeCount: (Int) -> Void = { _ in }
    ) async throws -> DlnaDevice {
        guard let address = DlnaManualAddress(input) else { throw DlnaError.invalidAddress }
        try Task.checkCancellation()
        // A full description URL identifies one exact resource, including its query.
        if let url = address.url {
            onProbeCount(1)
            let response = await read(url, 4)
            try Task.checkCancellation()
            return try response.get()
        }
        var errors: [DlnaError] = []
        var tried = Set<URL>()

        // 阶段 0：显式端口常见路径（裸 IP 时为空）
        let preferredURLs = address.preferred.filter { tried.insert($0).inserted }
        if !preferredURLs.isEmpty {
            let probe = await firstDevice(preferredURLs, read: read)
            onProbeCount(probe.attempted)
            try Task.checkCancellation()
            if let device = probe.device { return device }
            errors.append(contentsOf: probe.errors)
        }

        // 阶段 1：单播 M-SEARCH 候选按优先级分批探测（Renderer/AVTransport 先一批，失败后再试次级批）
        // 阶段 2：固定 HTTP 端口与路径兜底
        try Task.checkCancellation()
        let unicastStages = await unicastBatches(address.host)
        for batch in unicastStages + [address.fallback] {
            try Task.checkCancellation()
            let urls = batch.filter { tried.insert($0).inserted }
            guard !urls.isEmpty else { continue }
            let probe = await firstDevice(urls, read: read)
            onProbeCount(probe.attempted)
            try Task.checkCancellation()
            if let device = probe.device { return device }
            errors.append(contentsOf: probe.errors)
        }

        throw DlnaScanResult.readFailure(errors) ?? DlnaError.notARenderer
    }

    private static func firstDevice(_ urls: [URL],
                                    read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>)
        async -> (device: DlnaDevice?, errors: [DlnaError], attempted: Int) {
        await withTaskGroup(of: Result<DlnaDevice, DlnaError>.self) { group in
            var errors: [DlnaError] = []
            var remaining = urls.makeIterator()
            var attempted = 0
            for _ in 0..<min(maxConcurrentDescriptions, urls.count) {
                if let url = remaining.next() {
                    attempted += 1
                    group.addTask { await read(url, 2.5) }
                }
            }
            while let response = await group.next() {
                if Task.isCancelled { break }
                switch response {
                case .success(let device):
                    group.cancelAll()
                    return (device, [], attempted)
                case .failure(let error):
                    errors.append(error)
                    if let url = remaining.next() {
                        attempted += 1
                        group.addTask { await read(url, 2.5) }
                    }
                }
            }
            return (nil, errors, attempted)
        }
    }

    private static func firstMatchingDevice(
        _ urls: [URL],
        matching predicate: @escaping @Sendable (DlnaDevice) -> Bool,
        read: @escaping @Sendable (URL, TimeInterval) async -> Result<DlnaDevice, DlnaError>
    ) async -> DlnaDevice? {
        await withTaskGroup(of: Result<DlnaDevice, DlnaError>.self) { group in
            var remaining = urls.makeIterator()
            for _ in 0..<min(maxConcurrentDescriptions, urls.count) {
                if let url = remaining.next() {
                    group.addTask { await read(url, 2.5) }
                }
            }
            while let response = await group.next() {
                if Task.isCancelled { break }
                if case .success(let device) = response, predicate(device) {
                    group.cancelAll()
                    return device
                }
                if let url = remaining.next() {
                    group.addTask { await read(url, 2.5) }
                }
            }
            return nil
        }
    }

    static func fetch(_ location: URL, manual: Bool, timeout: TimeInterval) async -> Result<DlnaDevice, DlnaError> {
        var request = URLRequest(url: location, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Echo/1.0 UPnP/1.1", forHTTPHeaderField: "User-Agent")
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (data, response) = try await DlnaNetwork.directSession.data(for: request)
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

    /// 仅当 id 为稳定 UDN（非描述 URL 退化生成）时，才允许按原 IP 单播恢复变更后的动态描述地址。
    var hasStableIdentity: Bool {
        !id.isEmpty && id != location.absoluteString
    }

    var unicastIPv4Host: String? {
        guard let host = location.host, DlnaParsing.isUnicastIPv4(host) else { return nil }
        return host
    }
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
