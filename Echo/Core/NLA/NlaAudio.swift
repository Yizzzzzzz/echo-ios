import AVFoundation
import Foundation

struct NlaAudioSegment: Sendable {
    let pcm: NlaPCM
    /// 片段第 0 个采样在整曲时间轴上的起点（毫秒）。
    let originMS: Int
    /// 整曲音频时长（秒）。
    let assetDuration: TimeInterval
}

struct NlaAudio {
    let song: Song
    let local: URL?
    let playing: ResolvedAudio?
    let quality: String
    let biliCookie: String?
    let inRoom: Bool

    /// 仅判断已落盘的本地文件、本地播放 URL 或完整缓存是否就绪；未命中返回 nil，绝不解析直链或下载。
    func localReadyURL() async -> URL? {
        guard song.platform != .ximalaya else { return nil }
        let fm = FileManager.default
        if let local, fm.isReadableFile(atPath: local.path) {
            return local
        }
        if let url = playing?.url, url.isFileURL, fm.isReadableFile(atPath: url.path) {
            return url
        }
        if let url = await CacheStore.shared.cachedFileURL(for: song), fm.isReadableFile(atPath: url.path) {
            return url
        }
        return nil
    }

    /// 仅对已落盘的本地/缓存文件按时间区间局部解码，绝不解析直链或下载。
    func localSamples(at url: URL, rangeMS: Range<Int>) async throws -> NlaAudioSegment {
        try await NlaWorker.shared.decode(url, rangeMS: rangeMS, expectedSongDuration: song.duration)
    }

    func samples(progress: @escaping NlaProgress) async throws -> NlaPCM {
        guard song.platform != .ximalaya else {
            throw NlaError("喜马拉雅有声内容不支持音频拉取与逐字对齐")
        }
        let fm = FileManager.default
        if let local, fm.isReadableFile(atPath: local.path) {
            progress("正在解码本地音频…")
            return try await NlaWorker.shared.decode(local, duration: song.duration)
        }
        if let url = playing?.url, url.isFileURL, fm.isReadableFile(atPath: url.path) {
            progress("正在读取本地音频…")
            return try await NlaWorker.shared.decode(url, duration: song.duration)
        }
        if let url = await CacheStore.shared.cachedFileURL(for: song) {
            progress("正在读取完整音频缓存…")
            return try await NlaWorker.shared.decode(url, duration: song.duration)
        }
        return try await Self.withAudioURL(playing: playing, inRoom: inRoom, duration: song.duration) {
            progress("正在解析歌曲播放地址…")
            return try await Resolver().resolve(song, quality: quality, mode: .download)
        } read: { url, headers in
            if url.isFileURL { return try await NlaWorker.shared.decode(url, duration: song.duration) }
            return try await download(url, headers: headers, progress: progress)
        }
    }

    /// 先用播放中的主备直链，再按下载模式解析一次。新签名或请求头可能复用相同 URL。
    static func withAudioURL<T>(playing: ResolvedAudio?, inRoom: Bool, duration: TimeInterval?,
                                resolve: () async throws -> ResolvedAudio,
                                read: (URL, [String: String]) async throws -> T) async throws -> T {
        let preview = NlaError("当前仅获取到试听片段，无法用于完整逐字对齐")
        func attempt(_ candidate: ResolvedAudio) async throws -> T {
            try Task.checkCancellation()
            guard !isPreviewDuration(expected: duration, actual: candidate.probedDuration) else { throw preview }
            if candidate.url.isFileURL { return try await read(candidate.url, candidate.headers) }
            var failure: Error = NlaError("无法获取音频，请先播放或下载后重试")
            var seen = Set<URL>()
            for url in [candidate.url] + candidate.backupURLs where seen.insert(url).inserted {
                try Task.checkCancellation()
                guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { continue }
                guard !url.isAudioPlaylist, url.pathExtension.lowercased() != "mpd" else {
                    failure = NlaError("当前音源为流媒体分片，无法临时拉取完整音频对齐")
                    continue
                }
                do {
                    return try await read(url, candidate.headers)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    failure = error
                }
            }
            throw failure
        }

        try Task.checkCancellation()
        if let playing, !playing.url.isFileURL {
            do { return try await attempt(playing) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                if inRoom { throw error }
            }
        }
        guard !inRoom else { throw NlaError("一起听正在等待房主音源，暂时不能对齐") }
        let fresh: ResolvedAudio
        do { fresh = try await resolve() }
        catch ResolverError.previewOnly { throw preview }
        return try await attempt(fresh)
    }

    private func download(_ url: URL, headers: [String: String], progress: @escaping NlaProgress) async throws -> NlaPCM {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("nla-align-temp", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -3600 { try? fm.removeItem(at: url) }
        }

        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = CacheStore.effectiveDownloadHeaders(
            for: url, baseHeaders: headers, biliCookie: biliCookie)
        request.setValue(BiliStreamPolicy.isBiliStreamURL(url) ? "bytes=0-" : nil, forHTTPHeaderField: "Range")
        let label = "正在临时下载音频（不进下载列表）…"
        progress(label)
        let (temp, mime) = try await NlaDownload.fetch(request, limit: NlaDownload.audioLimit) {
            progress(label + " " + $0)
        }
        defer { try? fm.removeItem(at: temp) }
        let ext = CacheStore.fileExtension(for: url, mimeType: mime)
        let file = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try fm.moveItem(at: temp, to: file)
        defer { try? fm.removeItem(at: file) }
        progress("正在解码临时音频…")
        return try await NlaWorker.shared.decode(file, duration: song.duration)
    }
}

extension NlaWorker {
    func audioDuration(_ url: URL) async throws -> TimeInterval {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else {
            throw NlaError("无法读取音频时长")
        }
        return seconds
    }

    fileprivate func decode(_ url: URL, duration: TimeInterval?) async throws -> NlaPCM {
        try await decodePCM(url, rangeMS: nil, expectedDuration: duration).pcm
    }

    func decode(_ url: URL, rangeMS: Range<Int>, expectedSongDuration: TimeInterval?) async throws -> NlaAudioSegment {
        guard rangeMS.lowerBound >= 0, rangeMS.upperBound > rangeMS.lowerBound else {
            throw NlaError("局部解码时间区间无效")
        }
        return try await decodePCM(url, rangeMS: rangeMS, expectedDuration: expectedSongDuration)
    }

    private func decodePCM(_ url: URL, rangeMS: Range<Int>?, expectedDuration: TimeInterval?) async throws -> NlaAudioSegment {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        var resolvedAssetDuration: TimeInterval = 0
        var clampedRangeMS: Range<Int>?
        if let rangeMS {
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else {
                throw NlaError("无法读取音频时长")
            }
            guard !isPreviewDuration(expected: expectedDuration, actual: seconds) else {
                throw NlaError("本地音频与歌曲时长差距过大，可能是试听片段")
            }
            guard seconds >= NlaAutoOffsetConfig.minAudioDurationSeconds,
                  seconds <= NlaAutoOffsetConfig.maxAudioDurationSeconds else {
                throw NlaError("音频时长超出自动校准范围")
            }
            let assetEndMS = Int((seconds * 1000).rounded(.down))
            let startMS = max(0, rangeMS.lowerBound)
            let endMS = min(assetEndMS, rangeMS.upperBound)
            guard endMS > startMS else {
                throw NlaError("局部解码时间区间无效")
            }
            resolvedAssetDuration = seconds
            clampedRangeMS = startMS..<endMS
        }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw NlaError("音频文件没有可解码的音轨")
        }
        let reader = try AVAssetReader(asset: asset)
        if let clampedRangeMS {
            reader.timeRange = CMTimeRange(
                start: CMTime(value: Int64(clampedRangeMS.lowerBound), timescale: 1000),
                duration: CMTime(value: Int64(clampedRangeMS.upperBound - clampedRangeMS.lowerBound), timescale: 1000)
            )
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw NlaError("不支持此音频格式") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? NlaError("无法开始解码音频") }
        defer { reader.cancelReading() }

        var rate = 0.0
        var originMS = clampedRangeMS?.lowerBound ?? 0
        var sampler = NlaResampler(rate: Double(NlaSpec.rate))
        while try autoreleasepool(invoking: { () throws -> Bool in
            try Task.checkCancellation()
            guard let buffer = output.copyNextSampleBuffer() else { return false }
            guard let format = CMSampleBufferGetFormatDescription(buffer),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(buffer),
                  (1000...768000).contains(asbd.mSampleRate), asbd.mChannelsPerFrame > 0,
                  asbd.mChannelsPerFrame <= 64, asbd.mBytesPerFrame == 4 * asbd.mChannelsPerFrame else {
                throw NlaError("PCM 音频格式异常")
            }
            if rate == 0 {
                rate = asbd.mSampleRate
                sampler = NlaResampler(rate: rate)
                // AVAssetReader 按轨道时间线输出，避免再次扣除编码延迟。
                let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                if clampedRangeMS == nil {
                    if pts.isFinite, pts > 0.020 {
                        for _ in 0..<Int(min(0.5, pts) * rate) { sampler.push(0) }
                    }
                    originMS = 0
                } else if pts.isFinite, pts >= 0 {
                    if clampedRangeMS?.lowerBound == 0, pts > 0.020, pts <= 0.5 {
                        for _ in 0..<Int(pts * rate) { sampler.push(0) }
                        originMS = 0
                    } else {
                        originMS = Int((pts * 1000).rounded())
                    }
                }
            }
            guard rate == asbd.mSampleRate else { throw NlaError("音频采样率中途变化") }
            let channels = Int(asbd.mChannelsPerFrame)
            let size = CMBlockBufferGetDataLength(block)
            guard size > 0, size == CMSampleBufferGetNumSamples(buffer) * channels * 4 else {
                throw NlaError("PCM 数据长度异常")
            }
            var floats = [Float](repeating: 0, count: size / 4)
            let status: OSStatus = floats.withUnsafeMutableBytes { buf in
                guard let base = buf.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: base)
            }
            guard status == noErr else { throw NlaError("读取 PCM 失败") }
            for start in stride(from: 0, to: floats.count, by: channels) {
                var sum: Float = 0
                for c in 0..<channels { sum += floats[start + c] }
                guard sum.isFinite else { throw NlaError("音频包含无效采样") }
                sampler.push(sum / Float(channels))
            }
            guard sampler.samples.count <= NlaSpec.maxSamples else { throw NlaError("音频时长超过 20 分钟上限") }
            return true
        }) {}
        guard reader.status == .completed else { throw reader.error ?? NlaError("音频解码未完成") }
        let samples = sampler.finish()
        if clampedRangeMS == nil {
            try NlaSpec.validate(samples: samples.count, expectedSeconds: expectedDuration)
            resolvedAssetDuration = Double(samples.count) / Double(NlaSpec.rate)
        } else {
            try NlaSpec.validate(samples: samples.count, expectedSeconds: nil)
        }
        return NlaAudioSegment(pcm: samples, originMS: originMS, assetDuration: resolvedAssetDuration)
    }
}
