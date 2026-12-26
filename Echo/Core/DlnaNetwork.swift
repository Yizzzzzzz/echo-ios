import Darwin
import Foundation
import OSLog

enum DlnaNetwork {
    struct InterfaceInfo: Equatable, Sendable {
        let name: String
        let address: String
        var netmask: String = "255.255.255.0"
        var type = "LAN"

        func subnetUnicastHosts(limit: Int = 254) -> [String] {
            DlnaNetwork.subnetUnicastHosts(address: address, netmask: netmask, limit: limit)
        }
    }

    /// 专用于局域网 DLNA 描述 XML 与 SOAP 请求的直连 URLSession，显式清空代理配置，
    /// 避免手机开启代理/VPN 时劫持局域网 HTTP 流量。
    static let directSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// 计算当前接口所在子网的单播主机列表：
    /// - 从 netmask 计算网段；大于 /24（如 /16、/20）截断到本机所在的 /24；
    /// - 排除网络号、广播地址和本机地址。
    static func subnetUnicastHosts(address: String, netmask: String, limit: Int = 254) -> [String] {
        guard limit > 0, DlnaParsing.isUnicastIPv4(address) else { return [] }
        var ipAddr = in_addr()
        guard inet_pton(AF_INET, address, &ipAddr) == 1 else { return [] }
        let ip = UInt32(bigEndian: ipAddr.s_addr)

        let slash24: UInt32 = 0xFFFF_FF00
        var mask = slash24
        var maskAddr = in_addr()
        if inet_pton(AF_INET, netmask, &maskAddr) == 1 {
            let parsed = UInt32(bigEndian: maskAddr.s_addr)
            let inverted = ~parsed
            let isContiguous = parsed != 0 && (inverted & (inverted &+ 1)) == 0
            if isContiguous {
                mask = parsed
            }
        }

        // 大于 /24 的网段（如 /16）截断到本机所在的 /24，避免扫描过多主机。
        let effectiveMask: UInt32 = mask < slash24 ? slash24 : mask
        let network = ip & effectiveMask
        let broadcast = network | ~effectiveMask
        let firstHost = UInt64(network) + 1
        guard broadcast > 0 else { return [] }
        let lastHost = UInt64(broadcast) - 1
        guard firstHost <= lastHost else { return [] }

        var hosts: [String] = []
        hosts.reserveCapacity(min(limit, Int(lastHost - firstHost + 1)))
        for value in firstHost...lastHost {
            let candidate = UInt32(value)
            if candidate == ip { continue }
            if let formatted = ipv4String(in_addr(s_addr: candidate.bigEndian)) {
                hosts.append(formatted)
                if hosts.count >= limit { break }
            }
        }
        return hosts
    }

    static func select(_ interfaces: [InterfaceInfo], path: [String]?) -> [InterfaceInfo] {
        // The default path can hide LAN links behind a VPN. Only fall back to
        // active physical enN links when the monitor supplies no LAN names.
        guard let path, !path.isEmpty else {
            return interfaces.filter { $0.name.range(of: #"^en[0-9]+$"#, options: .regularExpression) != nil }
                .sorted { $0.name < $1.name }
        }
        return path.flatMap { name in interfaces.filter { $0.name == name } }
    }

    static func interfaces() async -> [InterfaceInfo] {
        let path = await NetworkPathObserver.shared.lanInterfaces
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else {
            let code = errno
            DlnaDiscovery.log.error("getifaddrs errno=\(code)")
            return []
        }
        defer { freeifaddrs(head) }
        var results: [InterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            if let address = ipv4String(sin.sin_addr), address != "0.0.0.0" {
                var netmask = "255.255.255.0"
                if let maskPtr = current.pointee.ifa_netmask {
                    let family = maskPtr.pointee.sa_family
                    let minLen = (MemoryLayout<sockaddr_in>.offset(of: \.sin_addr) ?? 4) + MemoryLayout<in_addr>.size
                    if family == sa_family_t(AF_INET) || (family == 0 && Int(maskPtr.pointee.sa_len) >= minLen) {
                        let maskSin = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                        if let parsed = ipv4String(maskSin.sin_addr), parsed != "0.0.0.0" {
                            netmask = parsed
                        }
                    }
                }
                let type = path?.first { $0.name == name }?.type ?? "LAN"
                results.append(InterfaceInfo(name: name, address: address, netmask: netmask, type: type))
            }
        }
        return select(results, path: path?.map { $0.name })
    }

    // A UDP connect asks the routing table for the source address without
    // sending a packet. Never advertise an address on a cellular or VPN link.
    static func lanIPAddress(to host: String) async -> String? {
        let lan = await interfaces()
        guard !lan.isEmpty else { return nil }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "1900", &hints, &head) == 0, let head else { return nil }
        defer { freeaddrinfo(head) }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let item = cursor {
            defer { cursor = item.pointee.ai_next }
            guard connect(fd, item.pointee.ai_addr, item.pointee.ai_addrlen) == 0 else { continue }
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let status = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
            }
            if status == 0, let ip = ipv4String(addr.sin_addr), lan.contains(where: { $0.address == ip }) {
                return ip
            }
        }
        return nil
    }

    private static func ipv4String(_ addr: in_addr) -> String? {
        var copy = addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &copy, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: buffer)
    }
}

// The same ephemeral socket sends M-SEARCH and receives unicast replies.
enum DlnaSocket {
    static let multicast = "239.255.255.250"
    static let broadcast = "255.255.255.255"

    struct Report: Equatable, Sendable {
        var stage: String = "multicast"
        var interfaceName: String? = nil
        var attempts = 0
        var failures = 0
        var packets = 0
        var errors: [String: Int32] = [:]

        init(
            stage: String = "multicast",
            interfaceName: String? = nil,
            attempts: Int = 0,
            failures: Int = 0,
            packets: Int = 0,
            errors: [String: Int32] = [:]
        ) {
            self.stage = stage
            self.interfaceName = interfaceName
            self.attempts = attempts
            self.failures = failures
            self.packets = packets
            self.errors = errors
        }

        mutating func record(_ stage: String, _ code: Int32 = errno) {
            errors[stage] = code
            DlnaDiscovery.log.error("\(stage, privacy: .public) errno=\(code)")
        }

        var hasPermissionError: Bool {
            errors.values.contains(EPERM) || errors.values.contains(EACCES)
        }
    }

    // Keep the blocking poll off Swift's cooperative executor. Capture errno
    // before resuming on a potentially different thread.
    private static func waitForReply(_ fd: Int32, milliseconds: Int32) async -> (events: Int16, error: Int32) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let status = poll(&descriptor, 1, milliseconds)
                let code: Int32 = status < 0 ? errno : 0
                continuation.resume(returning: (descriptor.revents, code))
            }
        }
    }

    static func search(
        host: String,
        interface: DlnaNetwork.InterfaceInfo?,
        timeout: TimeInterval,
        mx: Int = 2,
        sendRounds: [TimeInterval]? = nil,
        port: UInt16 = 1900,
        includeBroadcast: Bool = false,
        searchTargets: [String] = DlnaDiscovery.targets,
        receiveResponse: (SsdpResponse) -> Void = { _ in },
        receive: (URL) -> Void
    ) async -> Report {
        let isMulticast = (host == Self.multicast)
        var result = Report(stage: isMulticast ? "multicast" : "unicast", interfaceName: interface?.name)
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { result.record("socket"); return result }
        defer { close(fd) }

        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var local = sockaddr_in()
        local.sin_len = UInt8(size)
        local.sin_family = sa_family_t(AF_INET)
        var broadcastEnabled = false
        if let interface {
            var address = in_addr(s_addr: inet_addr(interface.address))
            local.sin_addr = address
            if isMulticast {
                guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size)) == 0
                else { result.record("IP_MULTICAST_IF"); return result }
                var ttl: UInt8 = 4
                guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, 1) == 0
                else { result.record("IP_MULTICAST_TTL"); return result }
                if includeBroadcast {
                    var on: Int32 = 1
                    if setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 {
                        broadcastEnabled = true
                    } else {
                        result.record("SO_BROADCAST")
                    }
                }
            }
        } else if !isMulticast, let lanIP = await DlnaNetwork.lanIPAddress(to: host) {
            local.sin_addr = in_addr(s_addr: inet_addr(lanIP))
        }

        var bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        if bound != 0, interface == nil, !isMulticast {
            local.sin_addr = in_addr(s_addr: in_addr_t(0))
            bound = withUnsafePointer(to: &local) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
            }
        }
        guard bound == 0 else { result.record("bind"); return result }

        var target = sockaddr_in()
        target.sin_len = UInt8(size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        target.sin_addr = in_addr(s_addr: inet_addr(host))

        var broadcastTarget = sockaddr_in()
        broadcastTarget.sin_len = UInt8(size)
        broadcastTarget.sin_family = sa_family_t(AF_INET)
        broadcastTarget.sin_port = port.bigEndian
        broadcastTarget.sin_addr = in_addr(s_addr: inet_addr(Self.broadcast))

        let start = ProcessInfo.processInfo.systemUptime
        let rounds = sendRounds ?? DlnaDiscovery.rounds(timeout: timeout)
        var round = 0
        var buffer = [UInt8](repeating: 0, count: 16384)
        while !Task.isCancelled {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard elapsed < timeout else { break }
            if round < rounds.count, elapsed >= rounds[round] {
                for st in searchTargets {
                    // UPnP 1.1 / Windows UPnP Device Host 要求 M-SEARCH 的 HOST 头保持 239.255.255.250:1900。
                    let payload = Array(DlnaParsing.mSearchRequest(host: Self.multicast, searchTarget: st, mx: mx).utf8)
                    let sent = payload.withUnsafeBufferPointer { buffer in
                        withUnsafePointer(to: &target) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(fd, buffer.baseAddress, buffer.count, MSG_DONTWAIT, $0, size)
                            }
                        }
                    }
                    result.attempts += 1
                    if sent != payload.count {
                        result.failures += 1
                        result.record("sendto", sent < 0 ? errno : EIO)
                    }
                    if broadcastEnabled {
                        let bSent = payload.withUnsafeBufferPointer { buffer in
                            withUnsafePointer(to: &broadcastTarget) {
                                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                    sendto(fd, buffer.baseAddress, buffer.count, MSG_DONTWAIT, $0, size)
                                }
                            }
                        }
                        if bSent != payload.count {
                            result.record("broadcast", bSent < 0 ? errno : EIO)
                        }
                    }
                    DlnaDiscovery.log.debug("round=\(round) ST=\(st, privacy: .public) sent=\(sent)")
                }
                round += 1
                if result.attempts == result.failures, let code = result.errors["sendto"],
                   code == EACCES || code == EPERM { break }
            }
            let next = round < rounds.count ? rounds[round] : timeout
            let ms = Int32(min(150, max(1, (next - elapsed) * 1000)))
            let reply = await waitForReply(fd, milliseconds: ms)
            if Task.isCancelled { break }
            if reply.error != 0 {
                if reply.error == EINTR { continue }
                result.record("poll", reply.error)
                break
            }
            if reply.events == 0 { continue }
            if reply.events & Int16(POLLIN) == 0 {
                var code: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) < 0 {
                    result.record("SO_ERROR")
                } else {
                    result.record("poll", code == 0 ? EIO : code)
                }
                break
            }
            let drainStart = ProcessInfo.processInfo.systemUptime
            var drained = 0
            var recvFailed = false
            while !Task.isCancelled && drained < 64 {
                let nowElapsed = ProcessInfo.processInfo.systemUptime - start
                guard nowElapsed < timeout else { break }
                if drained > 0 && (ProcessInfo.processInfo.systemUptime - drainStart) >= 0.05 { break }
                var sender = sockaddr_in()
                var senderLength = size
                let count = buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
                    withUnsafeMutablePointer(to: &sender) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &senderLength)
                        }
                    }
                }
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { break }
                    result.record("recv")
                    recvFailed = true
                    break
                }
                guard count > 0 else { break }
                drained += 1
                if !isMulticast, sender.sin_addr.s_addr != target.sin_addr.s_addr { continue }
                result.packets += 1
                if let response = DlnaParsing.parseSsdpResponse(Data(buffer.prefix(count))) {
                    receiveResponse(response)
                    receive(response.location)
                }
            }
            if recvFailed { break }
        }
        DlnaDiscovery.log.debug("stage=\(result.stage, privacy: .public) datagrams=\(result.packets)")
        return result
    }

    /// 单 UDP socket 对子网主机执行限速单播 M-SEARCH（MX: 1、间隔 2–3ms、末尾收包窗 1.5s），
    /// 无需 multicast entitlement，仅依赖本地网络权限。
    static func unicastSweep(
        hosts: [String],
        interface: DlnaNetwork.InterfaceInfo,
        searchTargets: [String] = DlnaDiscovery.unicastTargets,
        mx: Int = DlnaDiscovery.unicastSweepMX,
        port: UInt16 = 1900,
        pacingMilliseconds: UInt64 = 2,
        receiveWindow: TimeInterval = 1.5,
        receiveResponse: (SsdpResponse) -> Void = { _ in },
        receive: (URL) -> Void = { _ in }
    ) async -> Report {
        var result = Report(stage: "unicast", interfaceName: interface.name)
        guard !hosts.isEmpty, !searchTargets.isEmpty else { return result }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { result.record("socket"); return result }
        defer { close(fd) }

        var rcvBuf: Int32 = 262_144
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var local = sockaddr_in()
        local.sin_len = UInt8(size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr = in_addr(s_addr: inet_addr(interface.address))
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0 else { result.record("bind"); return result }

        let payloads = searchTargets.map { Array(DlnaParsing.unicastMSearchRequest(searchTarget: $0, mx: mx).utf8) }
        let targets: [sockaddr_in] = hosts.compactMap { host in
            var addr = in_addr()
            guard inet_pton(AF_INET, host, &addr) == 1 else { return nil }
            var sin = sockaddr_in()
            sin.sin_len = UInt8(size)
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_port = port.bigEndian
            sin.sin_addr = addr
            return sin
        }
        guard !targets.isEmpty else { return result }

        var buffer = [UInt8](repeating: 0, count: 16384)
        func drainAvailable(maxPackets: Int = 64, maxDuration: TimeInterval = 0.05) {
            let drainStart = ProcessInfo.processInfo.systemUptime
            var drained = 0
            while !Task.isCancelled && drained < maxPackets {
                if drained > 0 && (ProcessInfo.processInfo.systemUptime - drainStart) >= maxDuration {
                    break
                }
                var sender = sockaddr_in()
                var senderLength = size
                let count = buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
                    withUnsafeMutablePointer(to: &sender) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &senderLength)
                        }
                    }
                }
                if count < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { break }
                    result.record("recv")
                    break
                }
                guard count > 0 else { break }
                drained += 1
                result.packets += 1
                if let response = DlnaParsing.parseSsdpResponse(Data(buffer.prefix(count))) {
                    receiveResponse(response)
                    receive(response.location)
                }
            }
        }

        var permissionAborted = false
        var consecutivePermissionErrors = 0
        let pacingNs = pacingMilliseconds * 1_000_000

        outer: for payload in payloads {
            for item in targets {
                var target = item
                if Task.isCancelled { break outer }
                let sent = payload.withUnsafeBufferPointer { bytes in
                    withUnsafePointer(to: &target) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, size)
                        }
                    }
                }
                result.attempts += 1
                if sent != payload.count {
                    let code: Int32 = sent < 0 ? errno : EIO
                    result.failures += 1
                    result.record("sendto", code)
                    if code == EPERM || code == EACCES {
                        consecutivePermissionErrors += 1
                        if consecutivePermissionErrors >= 3 {
                            permissionAborted = true
                            break outer
                        }
                    } else {
                        consecutivePermissionErrors = 0
                    }
                } else {
                    consecutivePermissionErrors = 0
                }
                drainAvailable(maxPackets: 32, maxDuration: 0.01)
                if pacingNs > 0 {
                    try? await Task.sleep(nanoseconds: pacingNs)
                }
            }
        }

        if !permissionAborted && !Task.isCancelled && receiveWindow > 0 {
            let receiveStart = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - receiveStart
                guard elapsed < receiveWindow else { break }
                let ms = Int32(min(150, max(1, (receiveWindow - elapsed) * 1000)))
                let reply = await waitForReply(fd, milliseconds: ms)
                if Task.isCancelled { break }
                if reply.error != 0 {
                    if reply.error == EINTR { continue }
                    result.record("poll", reply.error)
                    break
                }
                if reply.events == 0 { continue }
                if reply.events & Int16(POLLIN) == 0 {
                    var code: Int32 = 0
                    var length = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length) < 0 {
                        result.record("SO_ERROR")
                    } else {
                        result.record("poll", code == 0 ? EIO : code)
                    }
                    break
                }
                let remainingBudget = max(0, receiveWindow - (ProcessInfo.processInfo.systemUptime - receiveStart))
                drainAvailable(maxPackets: 64, maxDuration: min(0.05, remainingBudget))
            }
        }
        DlnaDiscovery.log.debug("unicastSweep iface=\(interface.name, privacy: .public) attempts=\(result.attempts) failures=\(result.failures) packets=\(result.packets)")
        return result
    }
}
