import Darwin
import Foundation
import OSLog

enum DlnaNetwork {
    struct InterfaceInfo: Equatable {
        let name: String
        let address: String
        var type = "LAN"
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
                let type = path?.first { $0.name == name }?.type ?? "LAN"
                results.append(InterfaceInfo(name: name, address: address, type: type))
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

    struct Report {
        var attempts = 0
        var failures = 0
        var packets = 0
        var errors: [String: Int32] = [:]

        mutating func record(_ stage: String, _ code: Int32 = errno) {
            errors[stage] = code
            DlnaDiscovery.log.error("\(stage, privacy: .public) errno=\(code)")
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

    static func search(host: String, interface: DlnaNetwork.InterfaceInfo?, timeout: TimeInterval,
                       receive: (URL) -> Void) async -> Report {
        var result = Report()
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { result.record("socket"); return result }
        defer { close(fd) }

        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var local = sockaddr_in()
        local.sin_len = UInt8(size)
        local.sin_family = sa_family_t(AF_INET)
        if let interface {
            var address = in_addr(s_addr: inet_addr(interface.address))
            local.sin_addr = address
            guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size)) == 0
            else { result.record("IP_MULTICAST_IF"); return result }
            var ttl: UInt8 = 4
            guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, 1) == 0
            else { result.record("IP_MULTICAST_TTL"); return result }
        }
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0 else { result.record("bind"); return result }

        var target = sockaddr_in()
        target.sin_len = UInt8(size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = UInt16(1900).bigEndian
        target.sin_addr = in_addr(s_addr: inet_addr(host))
        let start = ProcessInfo.processInfo.systemUptime
        let rounds = DlnaDiscovery.rounds(timeout: timeout)
        var round = 0
        var buffer = [UInt8](repeating: 0, count: 16384)
        while !Task.isCancelled {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard elapsed < timeout else { break }
            if round < rounds.count, elapsed >= rounds[round] {
                for st in DlnaDiscovery.targets {
                    let payload = Array(DlnaParsing.mSearchRequest(host: host, searchTarget: st).utf8)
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
                if errno == EINTR || errno == EAGAIN { continue }
                result.record("recv")
                break
            }
            if interface == nil, sender.sin_addr.s_addr != target.sin_addr.s_addr { continue }
            result.packets += 1
            if let response = DlnaParsing.parseSsdpResponse(Data(buffer.prefix(count))) {
                receive(response.location)
            }
        }
        DlnaDiscovery.log.debug("datagrams=\(result.packets)")
        return result
    }
}
