import Foundation
import Network
import Darwin

@MainActor
final class LanDiscovery: NSObject, NetServiceDelegate {
    static let type = "_neriplayer._tcp"
    private var browser: NWBrowser?
    private var services = [String: NetService]()
    private var records = [String: [String: String]]()
    private var rooms = [String: LanDiscoveredRoom]()
    var changed: (([LanDiscoveredRoom]) -> Void)?
    var failed: (() -> Void)?

    func start() {
        guard browser == nil else { return }
        let current = NWBrowser(for: .bonjourWithTXTRecord(type: Self.type, domain: nil), using: .tcp)
        browser = current
        current.stateUpdateHandler = { [weak self, weak current] state in
            DispatchQueue.main.async {
                guard let self, let current, self.browser === current else { return }
                // 首次授权时可能进入 .waiting，保留浏览器继续扫描。
                if case .failed = state { self.stop(); self.failed?() }
            }
        }
        current.browseResultsChangedHandler = { [weak self, weak current] results, _ in
            DispatchQueue.main.async {
                guard let self, let current, self.browser === current else { return }
                self.resolve(results)
            }
        }
        current.start(queue: .main)
    }

    private func resolve(_ results: Set<NWBrowser.Result>) {
        var seen = Set<String>()
        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else { continue }
            seen.insert(name)
            if case .bonjour(let record) = result.metadata {
                records[name] = record.dictionary
            }
            if let service = services[name] {
                if service.port > 0 { resolved(service) }
                continue
            }
            let service = NetService(domain: domain, type: type.hasSuffix(".") ? type : type + ".", name: name)
            services[name] = service
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
        for key in services.keys.filter({ !seen.contains($0) }) {
            services.removeValue(forKey: key)?.stop()
            records[key] = nil
            rooms[key] = nil
        }
        publish()
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        DispatchQueue.main.async { [weak self] in self?.resolved(sender) }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        DispatchQueue.main.async { [weak self] in
            if self?.services[sender.name] === sender { self?.services[sender.name] = nil }
        }
    }

    private func resolved(_ service: NetService) {
        guard services[service.name] === service else { return }
        let resolvedTXT = service.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let txt = records[service.name] ?? resolvedTXT.mapValues { String(decoding: $0, as: UTF8.self) }
        let hosts = (service.addresses ?? []).compactMap { data -> String? in
            guard data.count >= MemoryLayout<sockaddr>.size else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = data.withUnsafeBytes { buffer in
                getnameinfo(buffer.bindMemory(to: sockaddr.self).baseAddress, socklen_t(data.count),
                            &host, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST)
            }
            return status == 0 ? String(cString: host) : nil
        }
        guard let host = hosts.first(where: { !$0.contains(":") }) ?? hosts.first else { return }
        let literal = host.contains(":") ? "[\(host)]" : host
        guard let address = LanAddress("\(literal):\(service.port)") else { return }
        rooms[service.name] = LanDiscoveredRoom(txt: txt, service: service.name, address: address)
        publish()
    }

    private func publish() {
        var ids = Set<String>()
        changed?(rooms.values.filter { ids.insert($0.id).inserted }.sorted { $0.name < $1.name })
    }

    func stop() {
        browser?.cancel()
        browser = nil
        services.values.forEach { $0.delegate = nil; $0.stop() }
        services.removeAll()
        records.removeAll()
        rooms.removeAll()
        publish()
    }
}
