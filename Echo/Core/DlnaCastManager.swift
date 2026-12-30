import Foundation
import Combine
import OSLog
import AVFoundation

// MARK: - Metadata + pure helpers (unit-tested)

struct DlnaCastMetadata: Equatable, Sendable {
    var title: String
    var artist: String
    var album: String?
    var coverURL: URL?
    var duration: TimeInterval?
    /// MIME hint; nil = guess from the stream URL extension.
    var mimeType: String?
}

enum DlnaSoap {
    static let avTransportType = "urn:schemas-upnp-org:service:AVTransport:1"
    static let renderingControlType = "urn:schemas-upnp-org:service:RenderingControl:1"

    static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    /// "H:MM:SS" as UPnP REL_TIME / duration expects.
    static func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(exactly: seconds.rounded()) ?? 0)
        return String(format: "%ld:%02ld:%02ld", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// Parses "H:MM:SS" / "MM:SS" (fraction allowed). "NOT_IMPLEMENTED" -> nil.
    static func parseTime(_ value: String?) -> TimeInterval? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "NOT_IMPLEMENTED" else { return nil }
        let parts = trimmed.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            // Double("inf")/Double("nan") parse successfully; a renderer
            // sending those must not poison position/duration.
            guard let number = Double(part), number.isFinite, number >= 0 else { return nil }
            total = total * 60 + number
        }
        return total.isFinite ? total : nil
    }

    static func didlLite(metadata: DlnaCastMetadata, streamURL: URL, mimeType: String) -> String {
        var resAttrs = "protocolInfo=\"http-get:*:\(xmlEscape(mimeType)):DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\""
        if let duration = metadata.duration, duration > 0 {
            resAttrs += " duration=\"\(formatTime(duration))\""
        }
        var inner = "<dc:title>\(xmlEscape(metadata.title))</dc:title>"
        inner += "<upnp:class>object.item.audioItem.musicTrack</upnp:class>"
        if !metadata.artist.isEmpty {
            inner += "<upnp:artist>\(xmlEscape(metadata.artist))</upnp:artist>"
            inner += "<dc:creator>\(xmlEscape(metadata.artist))</dc:creator>"
        }
        if let album = metadata.album, !album.isEmpty {
            inner += "<upnp:album>\(xmlEscape(album))</upnp:album>"
        }
        if let coverURL = metadata.coverURL {
            inner += "<upnp:albumArtURI>\(xmlEscape(coverURL.absoluteString))</upnp:albumArtURI>"
        }
        inner += "<res \(resAttrs)>\(xmlEscape(streamURL.absoluteString))</res>"
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
            "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
            "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
            "<item id=\"echo-track\" parentID=\"0\" restricted=\"1\">\(inner)</item></DIDL-Lite>"
    }

    static func envelope(serviceType: String, action: String, arguments: [(String, String)]) -> String {
        let args = arguments.map { "<\($0.0)>\(xmlEscape($0.1))</\($0.0)>" }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
            "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            "<s:Body><u:\(action) xmlns:u=\"\(serviceType)\">\(args)</u:\(action)></s:Body></s:Envelope>"
    }

    /// Extracts element text by local name from a SOAP response; also surfaces faults.
    static func parseResponseValues(_ data: Data) -> [String: String] {
        let parser = XMLParser(data: data)
        let delegate = DlnaSoapValueParser()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        return delegate.values
    }
}

final class DlnaSoapValueParser: NSObject, XMLParserDelegate {
    var values: [String: String] = [:]
    private var current = ""
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        current = elementName.components(separatedBy: ":").last ?? elementName
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.components(separatedBy: ":").last ?? elementName
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if local == current, !value.isEmpty, values[local] == nil {
            values[local] = value
        }
        text = ""
    }
}

// MARK: - Manager

/// DLNA lossless casting: discovery, local proxy, AVTransport/RenderingControl.
///
/// Handovers (cast / re-cast / stop / auto-next) are serialized behind a
/// simple async lock and stamped with a generation counter; every await in
/// the handover and poll paths re-checks the generation before mutating
/// state, so a replaced cast can never be clobbered by a stale completion.
/// Local playback is paused BEFORE the renderer is told to Play (no double
/// audio) and restored on failure. While casting, AudioPlayerManager routes
/// play/pause/seek/next/previous here and mirrors renderer position/state.
@MainActor
final class DlnaCastManager: ObservableObject {
    static let shared = DlnaCastManager()

    enum TransportState: String {
        case playing = "PLAYING"
        case paused = "PAUSED_PLAYBACK"
        case stopped = "STOPPED"
        case transitioning = "TRANSITIONING"
        case noMedia = "NO_MEDIA_PRESENT"
        case unknown = ""
    }

    @Published private(set) var devices: [DlnaDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var discoveryLimited = false
    @Published private(set) var discoveryMessage: String?
    @Published private(set) var scanDiagnostics: [String] = []
    @Published private(set) var manualDiagnostics: [String] = []
    @Published private(set) var savedDevices: [DlnaSavedDevice] = []
    @Published private(set) var activeDevice: DlnaDevice?
    @Published private(set) var transportState: TransportState = .unknown
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var volume: Int?
    @Published private(set) var isMuted = false
    @Published private(set) var currentTitle: String?
    @Published var errorMessage: String?

    var isCasting: Bool { activeDevice != nil }
    var isPlaying: Bool { transportState == .playing }

    /// Called once per track when the renderer reaches the end. Queue
    /// advance + next cast happen automatically; purely informational.
    var onTrackEnded: (() -> Void)?

    private let proxy = DlnaProxyServer()
    private weak var player: AudioPlayerManager?
    private var pollTask: Task<Void, Never>?
    private var delayedSeekTask: Task<Void, Never>?
    private var castingSongID: String?
    private var wasPlaying = false
    private var maxPositionSeen: TimeInterval = 0
    private var trackEndedFired = false
    @Published private(set) var isTransitioning = false
    @Published private(set) var stoppingCast = false
    var occupiesPlayback: Bool { isCasting || isTransitioning || stoppingCast }
    private var pollTick = 0
    private var transportRevision = 0
    private var seekRevision = 0
    private static let savedKey = "echo.dlna.saved.v1"
    private var deviceList = DlnaDeviceList()
    private var scanTask: Task<Void, Never>?
    private var manualRevision = 0
    private var reconnectRevision = 0

    /// Incremented on every handover/stop; stale async work checks it.
    private var castGeneration = 0
    /// Resolve generation already handled by a follow-cast, so the FM
    /// refill notify and the auto-next wait cannot double-cast one song.
    private var handledResolveGeneration: UUID?
    private var handoverBusy = false
    private var handoverWaiters: [CheckedContinuation<Void, Never>] = []

    /// Silent loop keeping the process (proxy + polling) alive in the
    /// background while casting; see startSilentKeepAlive().
    private var silentPlayer: AVAudioPlayer?
    private var interruptionObservation: AnyCancellable?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let saved = try? JSONDecoder().decode([DlnaSavedDevice].self, from: data) {
            savedDevices = saved
        }
        interruptionObservation = NotificationCenter.default
            .publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, self.activeDevice != nil,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                self.startSilentKeepAlive()
            }
    }

    func attach(player: AudioPlayerManager) {
        self.player = player
    }

    // MARK: Handover serialization

    private func acquireHandover() async {
        if !handoverBusy {
            handoverBusy = true
            return
        }
        await withCheckedContinuation { handoverWaiters.append($0) }
        // Ownership transferred by releaseHandover(); busy stays true.
    }

    private func releaseHandover() {
        if handoverWaiters.isEmpty {
            handoverBusy = false
        } else {
            handoverWaiters.removeFirst().resume()
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == castGeneration && activeDevice != nil
    }

    // MARK: Discovery

    func scan() {
        scanTask?.cancel()
        let token = deviceList.begin()
        devices = []
        isScanning = true
        discoveryLimited = false
        discoveryMessage = nil
        scanDiagnostics = []
        let saved = savedDevices
        scanTask = Task {
            async let verification: Void = self.verifySaved(saved, token: token)
            let result = await DlnaDiscovery.scan { [weak self] device in
                self?.receive(device, token: token)
            }
            await verification
            guard !Task.isCancelled, token == deviceList.generation else { return }
            isScanning = false
            discoveryLimited = result.limited && devices.isEmpty
            if devices.isEmpty, discoveryMessage == nil { discoveryMessage = result.message }
            scanDiagnostics = result.diagnosticLines
            LogStore.shared.log(result.diagnosticLines.joined(separator: " | "), category: "DLNA")
        }
    }

    private func verifySaved(_ saved: [DlnaSavedDevice], token: Int) async {
        await withTaskGroup(of: (DlnaSavedDevice, DlnaDevice?).self) { group in
            for entry in saved {
                group.addTask {
                    let outcome = await DlnaDiscovery.recoverSavedDevice(entry, timeout: 3)
                    if case .matched(let device, _) = outcome { return (entry, device) }
                    return (entry, nil)
                }
            }
            for await (entry, device) in group {
                guard let device,
                      !Task.isCancelled,
                      token == deviceList.generation,
                      savedDevices.contains(entry) else { continue }
                receive(device, token: token)
            }
        }
    }

    private func receive(_ device: DlnaDevice, token: Int) {
        guard token == deviceList.generation else { return }
        deviceList.accept(device, generation: token)
        if let saved = savedDevices.first(where: { $0.hasStableIdentity && $0.matches(device) }),
           deviceList.current.devices.contains(where: { $0.id == device.id && $0.location == device.location }),
           Self.applySavedUpdate(&savedDevices, replacing: saved, with: device) {
            persistSaved()
            DlnaDiscovery.log.info("saved device location updated via UDN match")
        }
        devices = deviceList.current.devices
    }

    func addManualDevice(input: String, replacing old: DlnaSavedDevice? = nil) async throws {
        manualRevision &+= 1
        let revision = manualRevision
        do {
            let outcome = await DlnaDiscovery.manualDeviceWithDiagnostics(input: input)
            try Task.checkCancellation()
            guard revision == manualRevision else { throw CancellationError() }
            manualDiagnostics = outcome.diagnostic.summaryLines
            LogStore.shared.log(outcome.diagnostic.summaryLines.joined(separator: " | "), category: "DLNA")
            let device = try outcome.result.get()
            reconnectRevision &+= 1
            if let old {
                guard savedDevices.contains(old) else { throw CancellationError() }
                deviceList.forget(old.id)
            }
            savedDevices.removeAll { $0.id == old?.id || $0.id == device.id || $0.location == device.location }
            savedDevices.append(DlnaSavedDevice(device))
            persistSaved()
            deviceList.add(device)
            devices = deviceList.current.devices
            discoveryLimited = false
            discoveryMessage = nil
            DlnaDiscovery.log.info("manual verification succeeded")
        } catch {
            DlnaDiscovery.log.info("manual verification failed")
            throw error
        }
    }

    func reconnect(_ entry: DlnaSavedDevice) async {
        let token = deviceList.generation
        reconnectRevision &+= 1
        let revision = reconnectRevision
        let manualRev = manualRevision
        let outcome = await DlnaDiscovery.recoverSavedDevice(entry, timeout: 4)
        guard !Task.isCancelled,
              token == deviceList.generation,
              revision == reconnectRevision,
              manualRev == manualRevision,
              savedDevices.contains(entry) else { return }
        switch outcome {
        case .matched(let device, let locationChanged):
            if locationChanged || entry.name != device.name,
               Self.applySavedUpdate(&savedDevices, replacing: entry, with: device) {
                persistSaved()
                DlnaDiscovery.log.info("reconnect updated saved device location via UDN match")
            }
            deviceList.add(device)
            discoveryLimited = false
            discoveryMessage = nil
        case .mismatchedDevice:
            deviceList.forget(entry.id)
            discoveryMessage = "地址对应的设备已变化，请修改地址后重新验证。"
        case .failed(let error):
            deviceList.forget(entry.id)
            discoveryMessage = error.errorDescription
        }
        devices = deviceList.current.devices
    }

    /// 按原 UDN 原地更新已保存设备的动态描述地址与名称，并去重冲突项；
    /// 若原条目已被删除或已被用户修改则拒绝覆盖。
    @discardableResult
    nonisolated static func applySavedUpdate(
        _ savedDevices: inout [DlnaSavedDevice],
        replacing entry: DlnaSavedDevice,
        with device: DlnaDevice
    ) -> Bool {
        guard entry.hasStableIdentity,
              entry.matches(device),
              let index = savedDevices.firstIndex(of: entry) else { return false }
        let updated = DlnaSavedDevice(device)
        guard updated != entry else { return false }
        savedDevices[index] = updated
        var cleaned: [DlnaSavedDevice] = []
        cleaned.reserveCapacity(savedDevices.count)
        for (i, item) in savedDevices.enumerated() {
            if i != index && (item.id == updated.id || item.location == updated.location) {
                continue
            }
            cleaned.append(item)
        }
        savedDevices = cleaned
        return true
    }

    func removeManualDevice(_ entry: DlnaSavedDevice) {
        guard savedDevices.contains(entry) else { return }
        savedDevices.removeAll { $0.id == entry.id }
        persistSaved()
        deviceList.forget(entry.id)
        devices = deviceList.current.devices
    }

    private func persistSaved() {
        UserDefaults.standard.set(try? JSONEncoder().encode(savedDevices), forKey: Self.savedKey)
    }

    // MARK: Casting entry points (serialized)

    /// Casts the player's current song to `device` at the current position.
    func castCurrent(to device: DlnaDevice) async {
        await acquireHandover()
        defer { releaseHandover() }
        let restoreWasPlaying = player?.isPlaying ?? false
        await castCurrentLocked(to: device, startPosition: nil,
                                restoreWasPlaying: restoreWasPlaying)
    }

    /// Re-casts the current song to the active device (replay routing).
    func recastCurrent(startPosition: TimeInterval) async {
        await acquireHandover()
        defer { releaseHandover() }
        guard let device = activeDevice else { return }
        await castCurrentLocked(to: device, startPosition: startPosition,
                                restoreWasPlaying: isPlaying)
    }

    /// Generic entry: coordinator-supplied resolved stream + metadata.
    func cast(to device: DlnaDevice, metadata: DlnaCastMetadata,
              audio: ResolvedAudio, startPosition: TimeInterval = 0) async throws {
        await acquireHandover()
        defer { releaseHandover() }
        try await performCastLocked(to: device, metadata: metadata, audio: audio,
                                    startPosition: startPosition, songID: nil,
                                    restoreWasPlaying: player?.isPlaying ?? false)
    }

    /// Manual next while casting: resolve successor without local playback.
    func castNext() async {
        await acquireHandover()
        defer { releaseHandover() }
        guard let device = activeDevice, let player else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        await handleAdvanceOutcome(player.advanceManuallyForCast(), on: device,
                                   stopOnFinished: false)
    }

    /// Manual previous while casting.
    func castPrevious() async {
        await acquireHandover()
        defer { releaseHandover() }
        guard let device = activeDevice, let player else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        await handleAdvanceOutcome(player.retreatForCast(), on: device,
                                   stopOnFinished: false)
    }

    /// Player changed song while casting (tap / FM refill / queue edit / source switch):
    /// the song is resolving with autoplay off; cast it once resolved.
    func castResolvedCurrentSong(
        targetGeneration: UUID,
        startPosition: TimeInterval = 0,
        restoreWasPlaying: Bool = true
    ) {
        Task {
            await acquireHandover()
            defer { releaseHandover() }
            guard handledResolveGeneration != targetGeneration,
                  let device = activeDevice else { return }
            isTransitioning = true
            defer { isTransitioning = false }
            switch await waitForResolved(before: targetGeneration, exactTarget: true) {
            case .resolved:
                handledResolveGeneration = targetGeneration
                await castCurrentLocked(to: device, startPosition: startPosition,
                                        restoreWasPlaying: restoreWasPlaying)
            case .superseded:
                return // a newer song change queued its own follow-cast
            case .failed:
                errorMessage = "这首歌加载失败，投屏已停止。"
                await stopCastLocked(resumeLocal: false)
            }
        }
    }

    /// Stops casting; optionally resumes local playback at the renderer
    /// position, but only if the player is still on the cast song.
    func stopCast(resumeLocal: Bool = true) async {
        await acquireHandover()
        defer { releaseHandover() }
        await stopCastLocked(resumeLocal: resumeLocal)
    }

    // MARK: Casting core (handover lock held)

    @discardableResult
    private func castCurrentLocked(to device: DlnaDevice, startPosition: TimeInterval?,
                                   restoreWasPlaying: Bool) async -> Bool {
        let admission = ListenTogetherCoordinator.shared.admission(.dlna)
        guard admission == .allowed else { errorMessage = admission.errorDescription; return false }
        guard let player, let song = player.currentSong else {
            errorMessage = DlnaError.noSong.errorDescription
            return false
        }
        guard let audio = player.currentResolvedAudio else {
            errorMessage = "这首歌还在加载，等能播放后再投屏。"
            return false
        }
        let metadata = DlnaCastMetadata(
            title: song.title, artist: song.artist, album: song.album,
            coverURL: song.coverURL,
            duration: player.duration > 0 ? player.duration : song.duration,
            mimeType: nil
        )
        do {
            try await performCastLocked(
                to: device, metadata: metadata, audio: audio,
                startPosition: startPosition ?? player.currentTime,
                songID: song.id, restoreWasPlaying: restoreWasPlaying)
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "投屏失败，请重试。"
            return false
        }
    }

    private func performCastLocked(to device: DlnaDevice, metadata: DlnaCastMetadata,
                                   audio: ResolvedAudio, startPosition: TimeInterval,
                                   songID: String?, restoreWasPlaying: Bool) async throws {
        let admission = ListenTogetherCoordinator.shared.admission(.dlna)
        guard admission == .allowed else { throw admission }
        castGeneration += 1
        let generation = castGeneration
        delayedSeekTask?.cancel()
        delayedSeekTask = nil
        pollTask?.cancel()
        pollTask = nil
        let previousDevice = activeDevice
        isTransitioning = true
        defer { isTransitioning = false }

        // No double audio: local pauses BEFORE the renderer is told to
        // Play (and before SetAVTransportURI, which some renderers start
        // buffering audibly). Restored below if the handover fails.
        player?.pauseLocalForCast()
        startSilentKeepAlive()

        let mime = metadata.mimeType
            ?? DlnaHttp.mimeType(forExtension: audio.url.pathExtension)
            ?? "audio/mpeg"
        var uriWasSet = false
        do {
            let streamURL = try await proxy.start(
                source: .init(url: audio.url, headers: audio.headers, mimeType: mime),
                rendererHost: device.avTransportControlURL.host ?? device.host)
            guard generation == castGeneration else { throw CancellationError() }
            let didl = DlnaSoap.didlLite(metadata: metadata, streamURL: streamURL, mimeType: mime)
            _ = try await soap(device.avTransportControlURL, device.avTransportServiceType,
                               "SetAVTransportURI",
                               [("InstanceID", "0"),
                                ("CurrentURI", streamURL.absoluteString),
                                ("CurrentURIMetaData", didl)],
                               deviceName: device.name)
            uriWasSet = true
            guard generation == castGeneration else { throw CancellationError() }
            _ = try await soap(device.avTransportControlURL, device.avTransportServiceType,
                               "Play", [("InstanceID", "0"), ("Speed", "1")],
                               deviceName: device.name)
            guard generation == castGeneration else { throw CancellationError() }
        } catch {
            // Failure clears casting entirely: stop the old renderer
            // explicitly (it may still be playing the previous cast) and
            // the target too if we already handed it a URI, then give
            // playback back to the phone if it was playing before.
            var toStop: [DlnaDevice] = []
            if let previousDevice { toStop.append(previousDevice) }
            if uriWasSet, !toStop.contains(where: { $0.id == device.id }) {
                toStop.append(device)
            }
            proxy.stop()
            stopSilentKeepAlive()
            activeDevice = nil
            castingSongID = nil
            transportState = .unknown
            currentTitle = nil
            wasPlaying = false
            await stopRenderers(toStop)
            if let player, restoreWasPlaying, player.currentSong != nil,
               !player.wantsLocalPlayback {
                let sameSong = songID != nil && player.currentSong?.id == songID
                player.resumeLocalAfterCast(position: sameSong ? startPosition : 0)
            } else {
                player?.endCastDisplay()
            }
            throw error
        }

        activeDevice = device
        castingSongID = songID
        currentTitle = metadata.title
        duration = metadata.duration ?? 0
        position = startPosition
        transportState = .transitioning
        wasPlaying = false
        maxPositionSeen = startPosition
        trackEndedFired = false
        errorMessage = nil
        player?.beginCastDisplay(position: startPosition, duration: duration, playing: true)
        startPolling(generation: generation)
        // Volume refresh is off the handover path: a slow RenderingControl
        // must not delay Play or hold the handover lock.
        Task { await refreshVolume(generation: generation) }
        if startPosition > 3 {
            // Best effort: many renderers need a moment before Seek works.
            let initialSeek = seekRevision
            delayedSeekTask = Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled, isCurrent(generation), initialSeek == seekRevision else { return }
                await seek(to: startPosition)
            }
        }
    }

    private func stopCastLocked(resumeLocal: Bool) async {
        stoppingCast = true
        defer { stoppingCast = false }
        castGeneration += 1
        delayedSeekTask?.cancel()
        delayedSeekTask = nil
        pollTask?.cancel()
        pollTask = nil
        let device = activeDevice
        let resumePosition = position
        let sameSong = castingSongID != nil && player?.currentSong?.id == castingSongID
        // Clear active state before any await so player controls stop
        // routing here and resumeLocalAfterCast sees a local player.
        activeDevice = nil
        castingSongID = nil
        transportState = .unknown
        currentTitle = nil
        wasPlaying = false
        trackEndedFired = false
        proxy.stop()
        stopSilentKeepAlive()
        if let device {
            _ = try? await soap(device.avTransportControlURL, device.avTransportServiceType,
                                "Stop", [("InstanceID", "0")], deviceName: device.name)
        }
        guard let player else { return }
        if resumeLocal, sameSong, player.currentSong != nil, !player.wantsLocalPlayback {
            player.resumeLocalAfterCast(position: resumePosition)
        } else {
            player.endCastDisplay()
            if !player.wantsLocalPlayback {
                try? AVAudioSession.sharedInstance()
                    .setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func stopRenderers(_ devices: [DlnaDevice]) async {
        for device in devices {
            _ = try? await soap(device.avTransportControlURL,
                                device.avTransportServiceType,
                                "Stop", [("InstanceID", "0")],
                                deviceName: device.name)
        }
    }

    // MARK: Controls (routed from player UI while casting)

    func togglePlayPause() async {
        if isPlaying {
            await pauseRemote()
        } else {
            await playRemote()
        }
    }

    func playRemote() async {
        guard let device = activeDevice, !isPlaying else { return }
        let generation = castGeneration
        transportRevision &+= 1
        defer { transportRevision &+= 1 }
        do {
            _ = try await soap(device.avTransportControlURL, device.avTransportServiceType,
                               "Play", [("InstanceID", "0"), ("Speed", "1")],
                               deviceName: device.name)
            guard isCurrent(generation) else { return }
            transportState = .playing
            wasPlaying = true
            player?.updateCastDisplay(position: position, duration: duration, playing: true)
        } catch {
            if isCurrent(generation) {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败，请重试。"
            }
        }
    }

    func pauseRemote() async {
        guard let device = activeDevice, isPlaying || transportState == .transitioning else { return }
        let generation = castGeneration
        transportRevision &+= 1
        defer { transportRevision &+= 1 }
        do {
            _ = try await soap(device.avTransportControlURL, device.avTransportServiceType,
                               "Pause", [("InstanceID", "0")], deviceName: device.name)
            guard isCurrent(generation) else { return }
            if let player, player.isCastDisplayActive {
                position = player.lyricClock.time()
            }
            transportState = .paused
            player?.updateCastDisplay(position: position, duration: duration, playing: false)
        } catch {
            if isCurrent(generation) {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "操作失败，请重试。"
            }
        }
    }

    func seek(to time: TimeInterval) async {
        guard let device = activeDevice, time.isFinite else { return }
        let generation = castGeneration
        transportRevision &+= 1
        defer { transportRevision &+= 1 }
        seekRevision &+= 1
        let revision = seekRevision
        let clamped = max(0, duration > 0 ? min(time, duration) : time)
        do {
            _ = try await soap(device.avTransportControlURL, device.avTransportServiceType,
                               "Seek",
                               [("InstanceID", "0"), ("Unit", "REL_TIME"),
                                ("Target", DlnaSoap.formatTime(clamped))],
                               deviceName: device.name)
            guard isCurrent(generation), revision == seekRevision else { return }
            // UI position moves only on SOAP success; on failure the
            // slider snaps back to the renderer's real position.
            position = clamped
            maxPositionSeen = clamped
            player?.updateCastDisplay(position: clamped, duration: duration, playing: isPlaying)
        } catch {
            if isCurrent(generation), revision == seekRevision {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "快进/快退失败，设备可能不支持。"
            }
        }
    }

    func setVolume(_ value: Int) async {
        guard let device = activeDevice, let url = device.renderingControlURL,
              let type = device.renderingControlServiceType else { return }
        let generation = castGeneration
        let clamped = max(0, min(100, value))
        do {
            _ = try await soap(url, type, "SetVolume",
                               [("InstanceID", "0"), ("Channel", "Master"),
                                ("DesiredVolume", "\(clamped)")],
                               deviceName: device.name)
            guard isCurrent(generation) else { return }
            volume = clamped
        } catch {
            if isCurrent(generation) {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "音量调节失败。"
            }
        }
    }

    func setMuted(_ muted: Bool) async {
        guard let device = activeDevice, let url = device.renderingControlURL,
              let type = device.renderingControlServiceType else { return }
        let generation = castGeneration
        do {
            _ = try await soap(url, type, "SetMute",
                               [("InstanceID", "0"), ("Channel", "Master"),
                                ("DesiredMute", muted ? "1" : "0")],
                               deviceName: device.name)
            guard isCurrent(generation) else { return }
            isMuted = muted
        } catch {
            if isCurrent(generation) {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "静音操作失败。"
            }
        }
    }

    func refreshVolume() async {
        await refreshVolume(generation: castGeneration)
    }

    private func refreshVolume(generation: Int) async {
        guard let device = activeDevice, let url = device.renderingControlURL,
              let type = device.renderingControlServiceType else {
            if isCurrent(generation) || activeDevice == nil { volume = nil }
            return
        }
        if let values = try? await soap(url, type, "GetVolume",
                                        [("InstanceID", "0"), ("Channel", "Master")],
                                        deviceName: device.name),
           isCurrent(generation),
           let raw = values["CurrentVolume"], let value = Int(raw) {
            volume = max(0, min(100, value))
        }
        if let values = try? await soap(url, type, "GetMute",
                                        [("InstanceID", "0"), ("Channel", "Master")],
                                        deviceName: device.name),
           isCurrent(generation),
           let raw = values["CurrentMute"] {
            isMuted = raw == "1" || raw.lowercased() == "true"
        }
    }

    // MARK: Polling / track-end / auto-next

    private func startPolling(generation: Int) {
        pollTask?.cancel()
        pollTick = 0
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, isCurrent(generation) else { return }
                await pollOnce(generation: generation)
            }
        }
    }

    private func pollOnce(generation: Int) async {
        guard let device = activeDevice, !isTransitioning else { return }
        pollTick += 1

        // Safety net: something started a different song locally while
        // casting (explicit song changes route through castResolvedCurrentSong
        // and keep local paused, so wantsLocalPlayback means double audio).
        if let player, let song = player.currentSong,
           let castingSongID, song.id != castingSongID, player.wantsLocalPlayback {
            await castCurrent(to: device)
            return
        }

        if let castingSongID, let song = player?.currentSong, song.id != castingSongID { return }
        let revision = transportRevision
        let load = player?.loadGeneration
        @MainActor func stillCurrent() -> Bool {
            isCurrent(generation) && !isTransitioning && revision == transportRevision
                && load == player?.loadGeneration && !Task.isCancelled
        }
        guard let info = try? await soap(device.avTransportControlURL,
                                         device.avTransportServiceType,
                                         "GetTransportInfo", [("InstanceID", "0")],
                                         deviceName: device.name),
              stillCurrent() else { return }
        let state = TransportState(rawValue: info["CurrentTransportState"] ?? "") ?? .unknown
        let pos = try? await soap(device.avTransportControlURL, device.avTransportServiceType,
                                  "GetPositionInfo", [("InstanceID", "0")], deviceName: device.name)
        guard stillCurrent() else { return }
        transportState = state
        if state == .playing { wasPlaying = true }
        let reported = DlnaSoap.parseTime(pos?["RelTime"])
        if let reported {
            position = reported
            maxPositionSeen = max(maxPositionSeen, reported)
        }
        if let dur = DlnaSoap.parseTime(pos?["TrackDuration"]), dur > 0 { duration = dur }
        // Missing RelTime is not a new sample of the last known position.
        player?.updateCastDisplay(position: reported, duration: duration,
                                  playing: state == .playing || state == .transitioning)
        if pollTick % 5 == 0 { await refreshVolume(generation: generation) }
        guard stillCurrent() else { return }

        let ended = (state == .stopped || state == .noMedia) && wasPlaying && !trackEndedFired
        // RelTime often resets to 0 once STOPPED, so judge by max seen.
        let nearEnd = duration <= 0 || maxPositionSeen >= duration - 4
        if ended && nearEnd {
            trackEndedFired = true
            onTrackEnded?()
            await advanceToNextTrack(on: device)
        }
    }

    private func advanceToNextTrack(on device: DlnaDevice) async {
        guard let player else {
            // No player attached: coordinator drives via onTrackEnded.
            await stopCast(resumeLocal: false)
            return
        }
        await acquireHandover()
        defer { releaseHandover() }
        // The cast may have been replaced/stopped while we waited.
        guard activeDevice?.id == device.id else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        await handleAdvanceOutcome(player.advanceAfterCastTrackEnd(), on: device,
                                   stopOnFinished: true)
    }

    /// Handover lock held. Resolves the successor without local playback,
    /// then casts it; repeat-one re-casts the same stream.
    private func handleAdvanceOutcome(_ outcome: AudioPlayerManager.CastAdvanceOutcome,
                                      on device: DlnaDevice,
                                      stopOnFinished: Bool) async {
        switch outcome {
        case .recastCurrent:
            await castCurrentLocked(to: device, startPosition: 0, restoreWasPlaying: true)
        case .resolvingTarget(let generation):
            await castWhenResolved(before: generation, exactTarget: true, on: device)
        case .resolvingAfter(let generation):
            await castWhenResolved(before: generation, exactTarget: false, on: device)
        case .finished:
            if stopOnFinished {
                await stopCastLocked(resumeLocal: false)
            }
        }
    }

    private func castWhenResolved(before: UUID, exactTarget: Bool, on device: DlnaDevice) async {
        switch await waitForResolved(before: before, exactTarget: exactTarget) {
        case .resolved:
            if let player { handledResolveGeneration = player.loadGeneration }
            await castCurrentLocked(to: device, startPosition: 0, restoreWasPlaying: true)
        case .superseded:
            return // newer song change queued its own follow-cast
        case .failed:
            errorMessage = "下一首加载失败，投屏已停止。"
            await stopCastLocked(resumeLocal: false)
        }
    }

    private enum ResolveWaitResult { case resolved, superseded, failed }

    /// Waits (~20s) for the successor to resolve, keyed on the player's
    /// load generation rather than songID so repeat-one / same-song
    /// successors are detected. A further generation change means the user
    /// picked another song meanwhile: superseded, not failed.
    private func waitForResolved(before: UUID, exactTarget: Bool) async -> ResolveWaitResult {
        guard let player else { return .failed }
        var targetGeneration: UUID? = exactTarget ? before : nil
        for _ in 0..<40 {
            if activeDevice == nil { return .failed }
            let generation = player.loadGeneration
            if let targetGeneration {
                if generation != targetGeneration { return .superseded }
            } else if generation != before {
                targetGeneration = generation
            }
            if targetGeneration != nil {
                if player.currentSong != nil, player.currentResolvedAudio != nil {
                    return .resolved
                }
                if player.currentResolvedAudio == nil, player.errorMessage != nil {
                    return .failed
                }
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return .failed
    }

    // MARK: Background keep-alive

    /// While casting, the phone is the stream server: if iOS suspends the
    /// app, the proxy and polling die and the renderer stalls. A looping
    /// silent AVAudioPlayer under the .playback category (audio background
    /// mode is already declared) keeps the process alive. Volume is 0 and
    /// the category/options match local playback, so resuming locally
    /// afterwards needs no session reconfiguration. Stopped on stopCast
    /// and on handover failure; restarted after an interruption ends.
    private func startSilentKeepAlive() {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions =
            UserDefaults.standard.bool(forKey: EchoPlayerStorageKeys.mixWithOthers)
                ? [.mixWithOthers] : []
        try? session.setCategory(.playback, mode: .default, options: options)
        try? session.setActive(true)
        if let silentPlayer, silentPlayer.isPlaying { return }
        guard let player = try? AVAudioPlayer(data: Self.silentWavData()) else { return }
        player.numberOfLoops = -1
        player.volume = 0
        player.prepareToPlay()
        player.play()
        silentPlayer = player
    }

    private func stopSilentKeepAlive() {
        silentPlayer?.stop()
        silentPlayer = nil
        // Deliberately no setActive(false) here: local resume reuses the
        // same .playback session; stopCastLocked deactivates only when
        // nothing will play locally.
    }

    /// 1s of 8kHz 16-bit mono silence as an in-memory WAV.
    private static func silentWavData() -> Data {
        let sampleRate = 8000
        let dataBytes = sampleRate * 2
        var data = Data()
        func appendLE32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        data.append(Data("RIFF".utf8))
        appendLE32(UInt32(36 + dataBytes))
        data.append(Data("WAVEfmt ".utf8))
        appendLE32(16)                 // fmt chunk size
        appendLE16(1)                  // PCM
        appendLE16(1)                  // mono
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2)) // byte rate
        appendLE16(2)                  // block align
        appendLE16(16)                 // bits per sample
        data.append(Data("data".utf8))
        appendLE32(UInt32(dataBytes))
        data.append(Data(count: dataBytes))
        return data
    }

    // MARK: SOAP transport

    @discardableResult
    private func soap(_ url: URL, _ serviceType: String, _ action: String,
                      _ arguments: [(String, String)],
                      deviceName: String? = nil) async throws -> [String: String] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        // serviceType is the exact string from the device description
        // (version preserved), as SOAPACTION requires.
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(DlnaSoap.envelope(serviceType: serviceType, action: action,
                                                  arguments: arguments).utf8)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await DlnaNetwork.directSession.data(for: request)
        } catch {
            throw DlnaError.deviceUnreachable(deviceName ?? url.host ?? "设备")
        }
        let values = DlnaSoap.parseResponseValues(data)
        if let fault = values["errorDescription"] ?? values["faultstring"] {
            throw DlnaError.soapFault(fault)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DlnaError.httpStatus(http.statusCode)
        }
        return values
    }
}
